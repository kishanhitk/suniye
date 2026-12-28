import SwiftUI

/// The Suniye keyboard shows its height editor for this screen's field. The keyboard keeps the
/// height, so this screen cannot show it.
struct KeyboardHeightView: View {
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Drag the Suniye keyboard up or down, then tap Done.")
                .font(.system(size: 17))
                .foregroundStyle(Palette.secondary)
            PracticeField(text: $text, contentType: .suniyeKeyboardHeight)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .navigationTitle("Keyboard height")
        .navigationBarTitleDisplayMode(.inline)
    }
}
