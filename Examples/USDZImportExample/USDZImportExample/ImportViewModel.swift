import Foundation
import MessUSDZImportKit
import Observation

@MainActor @Observable
final class ImportViewModel
{
    enum State
    {
        case idle
        case importing(USDZImportStage?)
        case success
        case partial
        case failure
        case cancelled
    }

    private(set) var state = State.idle
    private(set) var fileName = ""
    private(set) var detail = ""
    private(set) var rows: [SummaryRow] = []
    private(set) var issues: [IssueRow] = []
    private(set) var isCancelling = false
    var showsImporter = false
    private let files = ExampleFiles()
    private let importer: USDZImporter
    private var task: Task<Void, Never>?

    struct SummaryRow: Identifiable
    {
        let id: String
        let value: String
    }

    struct IssueRow: Identifiable
    {
        let id: Int
        let title: String
        let path: String
        let detail: String
    }

    init()
    {
        importer = USDZImporter(fileAccess: files)
    }

    var isImporting: Bool
    {
        if case .importing = state { return true }
        return false
    }

    var status: String
    {
        switch state
        {
            case .idle: return "Choose a USDZ file"
            case let .importing(stage): return isCancelling ? "Cancelling…" : stage?.rawValue ?? "Copying file"
            case .success: return "Import complete"
            case .partial: return "Partial import"
            case .failure: return "Import failed"
            case .cancelled: return "Import cancelled"
        }
    }

    func open(_ result: Result<[URL], Error>)
    {
        switch result
        {
            case let .success(urls):
                if let url = urls.first { start(url) }
            case let .failure(error):
                rows = []
                issues = []
                fileName = ""
                state = .failure
                detail = error.localizedDescription
        }
    }

    func start(_ url: URL)
    {
        guard isImporting == false else { return }
        fileName = url.lastPathComponent
        detail = ""
        rows = []
        issues = []
        isCancelling = false
        state = .importing(nil)
        task = Task
        {
            var managedURL: URL?
            var terminalState = State.success
            var terminalDetail = ""
            var summary: [SummaryRow] = []
            var reportIssues: [USDZImportIssue] = []
            do
            {
                let staged = try await files.stage(url)
                managedURL = staged
                let result = try await importer.importFile(staged)
                { [weak self] stage in
                    await self?.update(stage)
                }
                try Task.checkCancellation()
                terminalState = result.completeness == .complete ? .success : .partial
                reportIssues = result.issues
                summary = [
                    SummaryRow(id: "Nodes", value: result.nodes.count.formatted()),
                    SummaryRow(id: "Meshes", value: result.nodes.reduce(0) { $0 + $1.parts.count }.formatted()),
                    SummaryRow(id: "Resolved materials", value: result.materials.count.formatted()),
                    SummaryRow(id: "Unresolved materials", value: result.unresolvedMaterials.count.formatted()),
                    SummaryRow(id: "Textures", value: result.images.count.formatted()),
                    SummaryRow(id: "Vertices", value: result.vertexCount.formatted()),
                    SummaryRow(id: "Triangles", value: result.triangleCount.formatted()),
                    SummaryRow(id: "Source units", value: "\(result.sourceMetadata.metersPerUnit.formatted()) meters per unit"),
                    SummaryRow(id: "Source up axis", value: result.sourceMetadata.upAxis.rawValue.uppercased()),
                    SummaryRow(id: "Bounds minimum (m)", value: vectorText(result.bounds.minimum)),
                    SummaryRow(id: "Bounds maximum (m)", value: vectorText(result.bounds.maximum)),
                ]
                if let author = result.author { summary.append(SummaryRow(id: "Author", value: author)) }
                if let license = result.license { summary.append(SummaryRow(id: "License", value: license)) }
            }
            catch is CancellationError { terminalState = .cancelled }
            catch let failure as USDZImportFailure
            {
                terminalState = .failure
                reportIssues = failure.issues
                terminalDetail = failure.stage.rawValue + ": " + failure.localizedDescription
            }
            catch
            {
                terminalState = .failure
                terminalDetail = "Copying file: " + error.localizedDescription
            }
            if let managedURL { await files.discard(managedURL) }
            task = nil
            isCancelling = false
            rows = summary
            issues = reportIssues.enumerated().map { IssueRow(id: $0.offset, title: $0.element.disposition.rawValue, path: $0.element.sourcePath, detail: $0.element.reason.localizedDescription) }
            detail = terminalDetail
            state = terminalState
        }
    }

    func cancel()
    {
        isCancelling = true
        task?.cancel()
    }

    private func update(_ stage: USDZImportStage)
    {
        state = .importing(stage)
    }

    private func vectorText(_ value: SIMD3<Float>) -> String
    {
        [value.x, value.y, value.z].map { $0.formatted(.number.precision(.fractionLength(0 ... 3))) }.joined(separator: ", ")
    }
}
