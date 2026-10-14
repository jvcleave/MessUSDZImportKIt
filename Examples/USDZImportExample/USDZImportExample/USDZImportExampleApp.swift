import SwiftUI

@main
struct USDZImportExampleApp: App
{
    var body: some Scene
    {
        WindowGroup
        {
            ImportView()
        }
        .windowResizability(.contentMinSize)
    }
}
