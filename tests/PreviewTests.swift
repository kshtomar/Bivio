import AppKit
import PDFKit

/// Covers the PDF preview (SyncPDFView in Sources/SyncTeX.swift, and fitting in Sources/App.swift):
/// pages are marked as not being forms, so PDFKit's Vision form detection doesn't start; rapid
/// PDF swaps, as auto-compile makes while you type, don't pile up worker threads (the cause of the
/// 2026-12-04 hang); a manual zoom survives a rebuild; and Fit PDF to Window refits.
func runPreviewTests(_ app:AppController,_ t:TestReport) {
    do {try checkPreview(app,t)} catch {t.fail(error.localizedDescription)}
    t.finish()
}

private func threadCount()->Int {
    var list:thread_act_array_t?;var count:mach_msg_type_number_t=0
    guard task_threads(mach_task_self_,&list,&count) == KERN_SUCCESS else{return -1}
    if let list {vm_deallocate(mach_task_self_,vm_address_t(bitPattern:list),vm_size_t(Int(count)*MemoryLayout<thread_t>.stride))}
    return Int(count)
}

private func checkPreview(_ app:AppController,_ t:TestReport) throws {
    guard waitUntil(60,{!app.isBuilding && app.lastGoodPDF != nil && app.pdf.document != nil}),let built=app.lastGoodPDF else {t.fail("The fixture project builds and shows a PDF");return}
    app.window.makeKeyAndOrderFront(nil)

    // A multi-page document with equations, a table, code and figures: the bundled Sample Report.
    let fm=FileManager.default,sample=t.folder.appendingPathComponent("Sample Report")
    try? fm.removeItem(at:sample)
    try fm.copyItem(at:Bundle.main.resourceURL!.appendingPathComponent("Examples/Sample Report"),to:sample)
    let report=bundledCompiler().build(main:sample.appendingPathComponent("report.tex"),output:t.folder.appendingPathComponent("sample-out"))
    guard report.success,let reportPDF=report.pdf else {t.fail("The Sample Report builds: \(report.log.suffix(1500))");return}

    // 1. A PDF handed to the preview is marked as already checked for forms before PDFKit sees it.
    let performed=NSSelectorFromString("didPerformFormDetection")
    if let fresh=PDFDocument(url:reportPDF),let first=fresh.page(at:0),first.responds(to:performed) {
        app.pdf.document=fresh
        let flags=(0..<fresh.pageCount).compactMap{fresh.page(at:$0)?.value(forKey:"didPerformFormDetection") as? Bool}
        t.check(flags.count == fresh.pageCount && flags.allSatisfy{$0},"Every page handed to the preview is marked as already checked for forms, so PDFKit doesn't start Vision form detection (\(flags))")
    } else {t.note("This macOS has no form-detection page flags; the marking is skipped and nothing else changes")}

    // 2. Swapping PDFs quickly, as auto-compile does while typing, doesn't pile up threads. A coarse
    // guard: PDFKit's page rendering also uses short-lived worker threads, so the count moves a
    // little either way. Check 1 is the precise test; the hang came from dozens of stuck threads.
    _=waitUntil(3,{false})
    let before=threadCount()
    for i in 0..<40 {
        app.pdf.document=PDFDocument(url:reportPDF)
        if let page=app.pdf.document?.page(at:i % max(1,app.pdf.document?.pageCount ?? 1)) {app.pdf.go(to:page)}
        _=waitUntil(0.2,{false})
    }
    _=waitUntil(3,{false})
    let after=threadCount()
    t.check(before > 0 && after-before < 25,"40 rapid PDF swaps don't pile up worker threads (\(before) before, \(after) after)")

    // 3. A manual zoom is remembered and survives a rebuild; Fit PDF to Window refits.
    app.pdf.document=PDFDocument(url:built)
    app.fitPDF();_=waitUntil(1,{false});app.pdf.layoutDocumentView();_=waitUntil(0.3,{false})
    let fit=app.pdf.scaleFactor
    app.pdf.scaleFactor=fit*2;_=waitUntil(0.5,{false})
    t.check(!app.zoomFit,"A manual zoom turns off fitting in Bivio, not only in PDFKit")
    app.requestBuild()
    guard waitUntil(60,{!app.isBuilding}) else {t.fail("The rebuild finishes");return}
    t.check(abs(app.pdf.scaleFactor-fit*2) < 0.01,"A rebuild keeps a manual zoom instead of snapping back to fit (fit \(fit), now \(app.pdf.scaleFactor))")
    app.fitPDF();_=waitUntil(0.5,{false})
    t.check(app.zoomFit && app.pdf.autoScales && abs(app.pdf.scaleFactor-fit) < 0.01,"Fit PDF to Window returns to the fitted scale (\(fit), now \(app.pdf.scaleFactor))")
}
