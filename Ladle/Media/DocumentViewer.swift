import ApronKit
import SwiftUI

/// An uploaded Markdown or plain text file full screen, as apron-web's document viewer (#251,
/// #302, #303). Markdown renders as a message body does, but a file isn't a message, so `@names`,
/// `#rooms` and `:emoji:` stay as written. Plain text shows as written in the mono face, its long
/// lines running on sideways unless Wrap Lines, kept on this device, is on. Share hands the file on.
struct DocumentViewer: View {
    let name: String
    let file: URL
    let kind: TextDocument.Kind
    @AppStorage(TextDocument.wrapKey) private var wrap = false
    @Environment(\.dismiss) private var dismiss
    @State private var reading = Reading.loading

    private enum Reading {
        case loading
        case text(String)
        case tooLarge
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Palette.timeline)
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        if kind == .text {
                            Toggle(isOn: $wrap) { Label("Wrap Lines", systemImage: "arrow.turn.down.left") }
                        }
                        ShareLink(item: file)
                    }
                }
        }
        .task {
            let file = file
            let text = await Task.detached {
                // Read only after the size check, so a large file is never loaded whole.
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= TextDocument.maxBytes, let data = try? Data(contentsOf: file) else { return String?.none }
                return TextDocument.text(of: data)
            }.value
            reading = text.map(Reading.text) ?? .tooLarge
        }
    }

    @ViewBuilder
    private var content: some View {
        switch reading {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .tooLarge:
            ContentUnavailableView("Too large to show", systemImage: "doc.text",
                                   description: Text("This file is over 1 MB. Share it to open it in another app."))
        case .text(let text) where kind == .markdown:
            ScrollView {
                MessageBlocksView(blocks: MessageText.markdown(text), catalog: nil)
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .padding(Tokens.Space.s4)
                    // The web's 46rem cap, so lines read well on an iPad.
                    .frame(maxWidth: 736, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .text(let text):
            ScrollView(wrap ? .vertical : [.vertical, .horizontal]) {
                Text(text)
                    .apText(.ui, mono: true)
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: !wrap, vertical: true)
                    .padding(Tokens.Space.s4)
                    .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
            }
        }
    }
}
