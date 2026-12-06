import Foundation
import os

/// The queues Bivio's own background work runs on. Each has a "Bivio." label, so hang reports,
/// `sample` output and Instruments show Bivio's threads by name, apart from the unnamed threads
/// Apple's frameworks use. Each queue is serial: one piece of that kind of work at a time, so
/// Bivio's own work holds at most one worker thread per queue, however much is asked of it.
/// (Package downloads inside an install run in parallel, up to the number of CPU cores.)
enum WorkQueues {
    /// Compiles started from the editor or by agents.
    static let build = DispatchQueue(label: "Bivio.build", qos: .userInitiated)
    /// Package installs, with their test builds.
    static let packages = DispatchQueue(label: "Bivio.packages", qos: .userInitiated)
    /// Source ↔ PDF lookups; each waits for the sandboxed SyncTeX helper.
    static let syncTeX = DispatchQueue(label: "Bivio.syncTeX", qos: .userInitiated)
    /// Handwritten symbol recognition, for the Symbols view and for agents.
    static let symbols = DispatchQueue(label: "Bivio.symbols", qos: .userInitiated)
    /// The agent bridge: accepting connections, reading requests and writing replies. It reacts to
    /// socket events, so a connection that is waiting holds no thread.
    static let agentBridge = DispatchQueue(label: "Bivio.agentBridge", qos: .userInitiated)
    /// Checking the open project for changes made outside Bivio, off the main thread, so a project
    /// folder that stops answering (a stalled iCloud Drive) can't freeze Bivio.
    static let files = DispatchQueue(label: "Bivio.files", qos: .utility)
    /// PDF reconstruction waits on its isolated helper without occupying a compiler queue.
    static let pdfImport = DispatchQueue(label: "Bivio.pdfImport", qos: .userInitiated)
    /// Rendered examples in package descriptions.
    static let previews = DispatchQueue(label: "Bivio.previews", qos: .utility)

    static let all = [build, packages, syncTeX, symbols, agentBridge, files, pdfImport, previews]
}

/// Intervals for Instruments' Points of Interest track: compiles, PDF swaps, SyncTeX lookups and
/// agent requests, so a timeline shows what Bivio was doing when threads or CPU climbed.
let signposts = OSSignposter(subsystem: "Bivio", category: .pointsOfInterest)
