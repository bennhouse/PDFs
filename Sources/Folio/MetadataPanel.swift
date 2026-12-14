import PDFKit
import SwiftUI

/// Edit PDF document metadata (Title, Author, Subject, Keywords) inside a Reeder popup.
struct MetadataPanel: View {
    @Bindable var store = DocumentStore.shared
    let onClose: () -> Void

    @State private var title = ""
    @State private var author = ""
    @State private var subject = ""
    @State private var keywords = ""

    var body: some View {
        PopupShell(
            title: "Metadati documento",
            subtitle: store.documentTitle,
            maxWidth: 480,
            onClose: onClose
        ) {
            VStack(alignment: .leading, spacing: 12) {
                fieldRow("Titolo", placeholder: "Titolo del documento", text: $title)
                fieldRow("Autore", placeholder: "Nome autore", text: $author)
                fieldRow("Oggetto", placeholder: "Descrizione breve", text: $subject)
                fieldRow("Parole chiave", placeholder: "Separate da virgola", text: $keywords)
            }
        } footer: {
            QuietButton(title: "Annulla", action: onClose)
            Spacer()
            QuietButton(title: "Salva metadati", prominent: true) {
                store.updateMetadata(title: title, author: author, subject: subject, keywords: keywords)
                onClose()
            }
        }
        .onAppear {
            guard let attrs = store.document?.documentAttributes else { return }
            title = attrs[PDFDocumentAttribute.titleAttribute] as? String ?? ""
            author = attrs[PDFDocumentAttribute.authorAttribute] as? String ?? ""
            subject = attrs[PDFDocumentAttribute.subjectAttribute] as? String ?? ""
            if let list = attrs[PDFDocumentAttribute.keywordsAttribute] as? [String] {
                keywords = list.joined(separator: ", ")
            } else if let str = attrs[PDFDocumentAttribute.keywordsAttribute] as? String {
                keywords = str
            }
        }
    }

    private func fieldRow(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: TypeScale.small, weight: .semibold))
                .foregroundStyle(Color.quiet)
            ReederField(placeholder: placeholder, text: text)
        }
    }
}
