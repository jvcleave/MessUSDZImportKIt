import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View
{
    @State private var model = ImportViewModel()

    var body: some View
    {
        VStack(alignment: .leading, spacing: 20)
        {
            HStack
            {
                Text("USDZ Import").font(.title2.weight(.semibold))
                Spacer()
                Button("Import USDZ…") { model.showsImporter = true }
                    .keyboardShortcut("o")
                    .disabled(model.isImporting)
            }
            Divider()
            HStack(spacing: 12)
            {
                if model.isImporting { ProgressView().controlSize(.small) }
                else
                {
                    Image(systemName: statusSymbol)
                        .foregroundStyle(statusColor)
                        .font(.title2)
                }
                VStack(alignment: .leading, spacing: 5)
                {
                    Text(model.status).font(.headline)
                    if model.fileName.isEmpty == false
                    { Text(model.fileName).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                Spacer()
                if model.isImporting
                { Button("Cancel") { model.cancel() }.disabled(model.isCancelling) }
            }
            if model.detail.isEmpty == false
            {
                Text(model.detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView
            {
                LazyVStack(alignment: .leading, spacing: 16)
                {
                    Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10)
                    {
                        ForEach(model.rows)
                        { row in
                            GridRow
                            {
                                Text(row.id).foregroundStyle(.secondary)
                                Text(row.value).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if model.issues.isEmpty == false
                    {
                        Divider()
                        Text("Import issues").font(.headline)
                        ForEach(model.issues)
                        { issue in
                            VStack(alignment: .leading, spacing: 5)
                            {
                                Text(issue.title).font(.subheadline.weight(.semibold))
                                Text(issue.path).font(.caption).foregroundStyle(.secondary)
                                Text(issue.detail).font(.callout)
                            }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 420)
        .fileImporter(isPresented: $model.showsImporter, allowedContentTypes: [.usdz], allowsMultipleSelection: false, onCompletion: model.open)
        .onOpenURL { model.start($0) }
    }

    private var statusSymbol: String
    {
        switch model.state
        {
            case .success: return "checkmark.circle.fill"
            case .partial: return "exclamationmark.circle.fill"
            case .failure: return "exclamationmark.triangle.fill"
            case .cancelled: return "xmark.circle"
            default: return "doc.badge.arrow.up"
        }
    }

    private var statusColor: Color
    {
        switch model.state
        {
            case .success: return .green
            case .partial: return .orange
            case .failure: return .red
            default: return .secondary
        }
    }
}
