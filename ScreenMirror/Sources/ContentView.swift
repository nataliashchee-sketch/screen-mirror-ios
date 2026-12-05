import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Screen Mirroring", systemImage: "rectangle.on.rectangle")
                    Label("Photos", systemImage: "photo.on.rectangle")
                    Label("Videos", systemImage: "play.rectangle")
                } header: {
                    Text("Cast to TV")
                } footer: {
                    Text("Connect your iPhone and TV to the same Wi-Fi network.")
                }
            }
            .navigationTitle("Screen Mirror")
        }
    }
}

#Preview {
    ContentView()
}
