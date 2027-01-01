import SwiftUI

/// Full-screen page viewer: swipe or press left/right on the Siri Remote to turn pages.
struct PhotobookView: View {
    static let pageWidth = 2400

    let book: Book
    @State private var page = 0
    @State private var labelVisible = true
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            PageImage(book: book, page: page, width: Self.pageWidth) { image in
                image.resizable().scaledToFit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .id(page)

            if labelVisible {
                Text("\(book.title) · \(book.label(for: page))")
                    .font(.callout)
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 40)
                    .transition(.opacity)
            }
        }
        .focusable()
        .focused($focused)
        .onAppear { focused = true; flashLabel() }
        .onMoveCommand { direction in
            switch direction {
            case .left: turn(-1)
            case .right: turn(1)
            default: break
            }
        }
        .onPlayPauseCommand { withAnimation { labelVisible.toggle() } }
        .task(id: page) { await book.load(around: page, width: Self.pageWidth) }
    }

    private func turn(_ delta: Int) {
        let next = page + delta
        guard (0..<book.pageCount).contains(next) else { return }
        page = next
        flashLabel()
    }

    private func flashLabel() {
        withAnimation { labelVisible = true }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { labelVisible = false }
        }
    }
}
