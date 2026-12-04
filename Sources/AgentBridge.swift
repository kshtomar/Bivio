import Foundation
import AppKit
import Darwin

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
        let queue=DispatchQueue(label:"local.bivio.agent.accept")
        let source=DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
        source.setEventHandler { [weak self] in
            while true {
                let client=Darwin.accept(fd,nil,nil)
                if client<0 {break}
                var uid:uid_t=0,gid:gid_t=0
                guard getpeereid(client,&uid,&gid) == 0,uid == getuid() else {Darwin.close(client);continue}
                _=fcntl(client,F_SETFL,0)
                var timeout=timeval(tv_sec:Tuning.Agents.requestReadTimeout,tv_usec:0)
                _=setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
                var noSignal:Int32=1
                _=setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&noSignal,socklen_t(MemoryLayout<Int32>.size))
                DispatchQueue.global(qos:.userInitiated).async {[weak self] in self?.readRequest(client)}
            }
        }
        source.setCancelHandler {Darwin.close(fd);Darwin.unlink(path)}
        listener=source;source.resume()
    }
    deinit {listener?.cancel()}
    private func readRequest(_ fd:Int32) {
        var data=Data(),buffer=[UInt8](repeating:0,count:8192)
        while !data.contains(10),data.count<=Tuning.Agents.maxRequestBytes {
            let count=Darwin.read(fd,&buffer,buffer.count)
            if count<=0 {Darwin.close(fd);return}
            data.append(contentsOf:buffer.prefix(count))
        }
        guard data.count<=Tuning.Agents.maxRequestBytes,let end=data.firstIndex(of:10),
              let request=(try? JSONSerialization.jsonObject(with:data[..<end])) as? [String:Any],
              let id=request["id"] as? String,let method=request["method"] as? String,
              let params=request["params"] as? [String:Any] else {
            send(fd,["error":["code":"INVALID_REQUEST","message":"Expected one newline-delimited JSON request (maximum \(Tuning.Agents.maxRequestBytes >> 20) MiB)"]]);return
        }
        let expires=(request["expires_at"] as? Double) ?? 0
        DispatchQueue.main.async { [weak self] in
            guard let self=self,let app=self.app else {Darwin.close(fd);return}
            guard expires>Date().timeIntervalSince1970 else {self.send(fd,["id":id,"error":["code":"EXPIRED","message":"Request expired before execution"]]);return}
            app.handleAgentCall(method,params:params,expires:expires){result in
                switch result {
                case .success(let value):self.send(fd,["id":id,"result":value])
                case .failure(let error):
                    let agent=error as? AgentError
                    self.send(fd,["id":id,"error":["code":agent?.code ?? "APP_ERROR","message":error.localizedDescription]])
                }
            }
        }
    }
    private func send(_ fd:Int32,_ response:[String:Any]) {
        DispatchQueue.global(qos:.userInitiated).async {
            defer {Darwin.close(fd)}
            let fallback:[String:Any]=["id":response["id"] ?? "", "error":["code":"SERIALIZATION_ERROR","message":"App result could not be encoded as JSON"]]
            var data=(try? JSONSerialization.data(withJSONObject:response,options:[.sortedKeys])) ?? (try! JSONSerialization.data(withJSONObject:fallback))
            data.append(10)
            data.withUnsafeBytes {bytes in
                guard let base=bytes.baseAddress else{return}
                var offset=0
                while offset<data.count {
                    let count=Darwin.write(fd,base.advanced(by:offset),data.count-offset)
                    if count<=0 {break};offset += count
                }
            }
        }
    }
}
struct AgentError:LocalizedError {
    let code:String,message:String
    init(_ code:String,_ message:String){self.code=code;self.message=message}
    var errorDescription:String? {message}
}
