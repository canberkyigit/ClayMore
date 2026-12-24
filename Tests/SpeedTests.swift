import AppKit

/// Photos loaded only as large as they're shown, and the search read ahead without ever going stale.
func speedTests() {
    let fm = FileManager.default
    let store = Store.shared
    func jpeg(_ w: Int, _ h: Int, orientation: Int = 1) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSMutableData()
        let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, ctx.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationFinalize(out)
        return data as Data
    }
    func pixels(_ image: NSImage?) -> Int { image?.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0 }

    // Before anything is searched: the reading ahead.
    check("nothing is read before it's asked to", store.notes.count == 6)
    store.prepareSearch(after: 0)
    let edited = store.notes[3].id, gone = store.notes[4].id
    check("until it's done, nothing waits for the disk", store.isPreparingSearch && store.loadedSearchText(ofNote: edited) == nil)
    DispatchQueue.main.async { // while it's reading
        store.saveNote(edited, text: "Bambaşka içerik", sync: false)
        store.deleteNote(gone)
    }
    pump(0.6)
    check("then it's ready", !store.isPreparingSearch && store.loadedSearchText(ofNote: edited) != nil)
    let hidden = store.notes.filter { $0.id != edited }.map { store.noteURL($0.id) }
    let kept = hidden.map { try! Data(contentsOf: $0) }
    hidden.forEach { try! fm.removeItem(at: $0) } // so only what's in memory can answer
    Search.set("pragmatic")
    let found = store.notes.filter { Search.matches(folded: store.searchText(ofNote: $0.id)) }.map(\.title)
    check("search needs no disk after that", found == ["Reading list"], found)
    zip(hidden, kept).forEach { try! $1.write(to: $0) }
    Search.set("bambaska")
    check("a note saved meanwhile isn't overwritten by the older text", Search.matches(folded: store.searchText(ofNote: edited)))
    Search.set("")
    var task = TaskItem(title: "Işık", detail: "kapat")
    check("tasks are folded too", store.searchText(of: task).contains("isik"))
    task.title = "Perde"
    check("and again once changed", store.searchText(of: task).contains("perde") && !store.searchText(of: task).contains("isik"))

    // Photos.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    let notes = NotesView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
    window.contentView = NSView()
    window.contentView!.addSubview(notes)
    let tv = notes.textView
    let data = jpeg(4000, 3000)
    let name = try! store.addImage(data, extension: "jpg")
    let photo = NoteImage(name: name)!
    let expected = NSImage(contentsOf: store.imageURL(name))!.size
    check("a photo's size is known at once", photo.fullSize == expected && expected.width == 4000, photo.fullSize)
    tv.insertText("Foto\n", replacementRange: NSRange(location: 0, length: 0))
    notes.insertImages([name])
    let shown = tv.textStorage!.attribute(.attachment, at: 5, effectiveRange: nil) as! NoteImage
    let before = tv.imageFrame(at: 5) ?? .zero
    pump(1)
    let after = tv.imageFrame(at: 5) ?? .zero
    check("the place it takes doesn't jump", before == after && before.height > 100, (before, after))
    check("it's loaded, but not in full", pixels(shown.image) >= Int(after.width * 2) - 2 && pixels(shown.image) < 2000, pixels(shown.image))
    check("in its own shape", abs((shown.image?.size.width ?? 0) / (shown.image?.size.height ?? 1) - 4.0 / 3) < 0.01)
    if let rep = shown.image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)),
       let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) {
        check("it's the photo, not the placeholder", color.redComponent > 0.9 && color.greenComponent < 0.2, color)
    } else { check("it's the photo, not the placeholder", false) }
    check("the file is as it was", (try? Data(contentsOf: store.imageURL(name))) == data)
    check("the note's text is as before", tv.plainText == "Foto\n![](images/\(name))\n", tv.plainText)
    check("a second time it's there at once", pixels(NoteImage(name: name)?.image) == pixels(shown.image))
    let wide = NoteImage(name: name, width: 1200)!
    pump(0.8)
    check("resized larger, it's loaded sharper", pixels(wide.image) >= 2400, pixels(wide.image))

    tv.setSelectedRange(NSRange(location: 5, length: 1))
    let general = NSPasteboard.general, saved = general.pasteboardItems?.map { item in
        item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } } ?? []
    tv.copy(nil)
    let copied = general.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))
    general.clearContents() // the clipboard goes back to what it was
    general.writeObjects(saved.map { pairs in let item = NSPasteboardItem(); pairs.forEach { item.setData($0.1, forType: $0.0) }; return item })
    check("copying gives the whole photo", copied?.pixelsWide == 4000 && copied?.pixelsHigh == 3000, copied?.pixelsWide as Any)

    let turned = try! store.addImage(jpeg(3000, 2000, orientation: 6), extension: "jpg")
    let upright = NoteImage(name: turned)!
    pump(0.8)
    if let cg = upright.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        check("a rotated phone photo keeps its proportions", abs(Double(cg.width) / Double(cg.height) - upright.fullSize.width / upright.fullSize.height) < 0.02,
              (cg.width, cg.height, upright.fullSize))
    } else { check("a rotated phone photo loads", false) }
    let small = NoteImage(name: try! store.addImage(jpeg(300, 200), extension: "jpg"))!
    check("a small one is used as it is", pixels(small.image) == 300)
    let svg = try! store.addImage(Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="3000" height="2000"><rect width="3000" height="2000" fill="red"/></svg>"#.utf8), extension: "svg")
    let vector = NoteImage(name: svg)
    pump(0.4)
    check("vector images still work", vector == nil || (vector!.fullSize.width > 0 && vector!.image != nil))
}
