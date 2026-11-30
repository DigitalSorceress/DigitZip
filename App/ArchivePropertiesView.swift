import SwiftUI

/// The Properties / Get Info sheet: plain name–value rows in sections, like 7-Zip's
/// Properties window, rather than Finder's Get Info panel.
struct ArchivePropertiesView: View {
    struct Row: Identifiable {
        let id = UUID()
        let name: String
        let value: String
    }

    let title: String
    let sections: [[Row]]
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            ScrollView {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(sections.indices, id: \.self) { index in
                        if index > 0 {
                            Divider().gridCellUnsizedAxes(.horizontal).padding(.vertical, 4)
                        }
                        ForEach(sections[index]) { row in
                            GridRow {
                                Text(row.name)
                                    .foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(row.value)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            HStack {
                Spacer()
                Button("OK", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 360, idealHeight: 440)
    }
}
