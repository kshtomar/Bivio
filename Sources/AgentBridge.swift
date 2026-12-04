import Foundation
import AppKit
import Darwin
import os

// The bridge is local-only: filesystem permissions and peer UID isolate it to this user.
final class BivioAgentBridge {
    let path:String
    private var listener:DispatchSourceRead?
    private weak var app:AppController?
    init(app:AppController,path:String) throws {
        self.app=app;self.path=path
        let fm=FileManager.default,parent=URL(fileURLWithPath:path).deletingLastPathComponent()
        try fm.createDirectory(at:parent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let parentInfo=try fm.attributesOfItem(atPath:parent.path)
        guard (parentInfo[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),parentInfo[.type] as? FileAttributeType == .typeDirectory else {throw AgentError("BRIDGE_PATH","Bridge directory must belong to this user")}
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:parent.path)
        var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
        let bytes=Array(path.utf8CString)
        guard bytes.count<=MemoryLayout.size(ofValue:address.sun_path) else {throw AgentError("BRIDGE_PATH","Socket path is too long")}
        withUnsafeMutableBytes(of:&address.sun_path){buffer in buffer.copyBytes(from:bytes.map{UInt8(bitPattern:$0)})}
        address.sun_len=UInt8(MemoryLayout<sockaddr_un>.size)
        let fd=Darwin.socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else {throw AgentError("BRIDGE_START","Could not create local socket")}
        if fm.fileExists(atPath:path) {
            let connected=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
            if connected == 0 {Darwin.close(fd);throw AgentError("BRIDGE_IN_USE","Another Bivio instance owns this bridge")}
            let attrs=try fm.attributesOfItem(atPath:path)
            guard attrs[.type] as? FileAttributeType == .typeSocket,(attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {Darwin.close(fd);throw AgentError("BRIDGE_PATH","Refusing to replace a non-socket bridge path")}
            Darwin.unlink(path)
        }
        let bound=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        guard bound == 0,chmod(path,0o600) == 0,Darwin.listen(fd,16) == 0 else {Darwin.close(fd);throw AgentError("BRIDGE_START","Could not bind private local socket")}
        _=fcntl(fd,F_SETFL,O_NONBLOCK)
        let source=DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
        source.setEventHandler { [weak self] in
            while true {
                let client=Darwin.accept(fd,nil,nil)
                if client<0 {break}
                var uid:uid_t=0,gid:gid_t=0
                guard getpeereid(client,&uid,&gid) == 0,uid == getuid() else {Darwin.close(client);continue}
                guard let self else {Darwin.close(client);continue}
                self.open(client)
            }
        }
        source.setCancelHandler {Darwin.close(fd);Darwin.unlink(path)}
        listener=source;source.resume()
    }
    deinit {listener?.cancel()}

    // Every connection is handled on one serial queue (WorkQueues.agentBridge), driven by socket
    // events: reading waits for data without holding a thread, and replies go out through DispatchIO.
    // So the bridge uses at most one worker thread however many agents connect, and at most
    // Tuning.Agents.maxOpenConnections are open at once.
    private let queue=WorkQueues.agentBridge
    private final class Connection {
        let fd:Int32,opened=Date()
        var data=Data(),reader:DispatchSourceRead?,timer:DispatchSourceTimer?,io:DispatchIO?
        var receivedRequest=false,closed=false
        init(_ fd:Int32){self.fd=fd}
    }
    private var connections:[Int32:Connection]=[:]
    /// Connections open now (for tests and diagnostics).
    var openConnections:Int {queue.sync{connections.count}}

    private func open(_ fd:Int32) {
        var noSignal:Int32=1
        _=setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&noSignal,socklen_t(MemoryLayout<Int32>.size))
        _=fcntl(fd,F_SETFL,O_NONBLOCK)
        if connections.count >= Tuning.Agents.maxOpenConnections {
            // Make room by closing the oldest connection still sending its request; if every one is
            // already being answered, turn this one away.
            if let oldest=connections.values.filter({!$0.receivedRequest}).min(by:{$0.opened < $1.opened}) {finish(oldest)}
            else {Darwin.close(fd);return}
        }
        let connection=Connection(fd);connections[fd]=connection
        let reader=DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
        reader.setEventHandler{[weak self,weak connection] in if let self,let connection {self.read(connection)}}
        connection.reader=reader
        let timer=DispatchSource.makeTimerSource(queue:queue)
        timer.schedule(deadline:.now() + .seconds(Tuning.Agents.requestReadTimeout))
        timer.setEventHandler{[weak self,weak connection] in if let self,let connection {self.finish(connection)}}
        connection.timer=timer
        reader.resume();timer.resume()
    }

    private func read(_ connection:Connection) {
        var buffer=[UInt8](repeating:0,count:65536)
        while true {
            let count=Darwin.read(connection.fd,&buffer,buffer.count)
            if count>0 {connection.data.append(contentsOf:buffer.prefix(count))}
            else if count<0 && (errno == EAGAIN || errno == EWOULDBLOCK) {break}
            else {finish(connection);return}   // closed by the agent, or an error
            if connection.data.count>Tuning.Agents.maxRequestBytes || connection.data.contains(10) {break}
        }
        guard connection.data.count>Tuning.Agents.maxRequestBytes || connection.data.contains(10) else{return}
        connection.receivedRequest=true
        connection.reader?.cancel();connection.reader=nil;connection.timer?.cancel();connection.timer=nil
        let data=connection.data
        guard data.count<=Tuning.Agents.maxRequestBytes,let end=data.firstIndex(of:10),
              let request=(try? JSONSerialization.jsonObject(with:data[..<end])) as? [String:Any],
              let id=request["id"] as? String,let method=request["method"] as? String,
              let params=request["params"] as? [String:Any] else {
            reply(connection,["error":["code":"INVALID_REQUEST","message":"Expected one newline-delimited JSON request (maximum \(Tuning.Agents.maxRequestBytes >> 20) MiB)"]]);return
        }
        let expires=(request["expires_at"] as? Double) ?? 0
        let interval=signposts.beginInterval("Agent request",id:signposts.makeSignpostID(),"\(method, privacy: .public)")
        DispatchQueue.main.async { [weak self] in
            guard let self=self,let app=self.app else {self?.queue.async{self?.finish(connection)};return}
            guard expires>Date().timeIntervalSince1970 else {self.reply(connection,["id":id,"error":["code":"EXPIRED","message":"Request expired before execution"]]);return}
            app.handleAgentCall(method,params:params,expires:expires){result in
                signposts.endInterval("Agent request",interval)
                switch result {
                case .success(let value):self.reply(connection,["id":id,"result":value])
                case .failure(let error):
                    let agent=error as? AgentError
                    self.reply(connection,["id":id,"error":["code":agent?.code ?? "APP_ERROR","message":error.localizedDescription]])
                }
            }
        }
    }

    /// Sends one JSON line and closes the connection. Called from any thread.
    private func reply(_ connection:Connection,_ response:[String:Any]) {
        queue.async { [weak self] in
            guard let self,!connection.closed else{return}
            let fallback:[String:Any]=["id":response["id"] ?? "", "error":["code":"SERIALIZATION_ERROR","message":"App result could not be encoded as JSON"]]
            var data=(try? JSONSerialization.data(withJSONObject:response,options:[.sortedKeys])) ?? (try! JSONSerialization.data(withJSONObject:fallback))
            data.append(10)
            let fd=connection.fd
            let io=DispatchIO(type:.stream,fileDescriptor:fd,queue:self.queue){_ in Darwin.close(fd)}
            connection.io=io
            let timer=DispatchSource.makeTimerSource(queue:self.queue)
            timer.schedule(deadline:.now()+Tuning.Agents.replyWriteTimeout)
            timer.setEventHandler{[weak self] in self?.finish(connection)}
            connection.timer=timer;timer.resume()
            data.withUnsafeBytes{bytes in
                io.write(offset:0,data:DispatchData(bytes:bytes),queue:self.queue){[weak self] done,_,_ in
                    if done {self?.finish(connection)}
                }
            }
        }
    }

    /// Closes a connection and forgets it. On the bridge queue.
    private func finish(_ connection:Connection) {
        guard !connection.closed else{return}
        connection.closed=true
        connection.reader?.cancel();connection.timer?.cancel()
        if let io=connection.io {io.close(flags:.stop)} else {Darwin.close(connection.fd)}
        connections[connection.fd]=nil
    }
}
struct AgentError:LocalizedError {
    let code:String,message:String
    init(_ code:String,_ message:String){self.code=code;self.message=message}
    var errorDescription:String? {message}
}
