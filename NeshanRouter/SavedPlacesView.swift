import SwiftUI

struct SavedPlacesView: View {
    @ObservedObject var settings = AppSettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editingPlace: SavedPlace?
    @State private var showAddSheet = false

    var body: some View {
        NavigationStack {
            List {
                if settings.savedPlaces.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "mappin.slash")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("هنوز مکانی ذخیره نکرده‌اید")
                            .font(.headline)
                        Text("مکان‌های پرتکرار مثل «خونه» و «مطب» را اضافه کنید تا بتوانید بگویید «از خونه برم ...» یا «می‌خوام برم مطب».")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(settings.savedPlaces) { place in
                        Button {
                            editingPlace = place
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(place.name)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                if !place.aliases.isEmpty {
                                    Text("نام‌های دیگر: " + place.aliases.joined(separator: "، "))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(String(format: "%.5f, %.5f", place.latitude, place.longitude))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.blue)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            let id = settings.savedPlaces[idx].id
                            settings.deletePlace(id: id)
                        }
                    }
                }
            }
            .navigationTitle("مکان‌های ذخیره‌شده")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("بستن") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                EditSavedPlaceView(existing: nil)
            }
            .sheet(item: $editingPlace) { place in
                EditSavedPlaceView(existing: place)
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

struct EditSavedPlaceView: View {
    let existing: SavedPlace?
    @ObservedObject var settings = AppSettingsStore.shared
    @ObservedObject var location = LocationManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var aliasesText: String = ""
    @State private var latText: String = ""
    @State private var lngText: String = ""
    @State private var searchText: String = ""
    @State private var searchResults: [SearchPlaceResult] = []
    @State private var isSearching = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("مشخصات مکان") {
                    TextField("نام اصلی (مثلاً: خونه یا مطب)", text: $name)
                    TextField("نام‌های جایگزین با ویرگول (مثلاً: خانه، منزل)", text: $aliasesText)
                }

                Section("تعیین مختصات") {
                    Button {
                        location.requestPermissionAndRefresh()
                        if let loc = location.currentLocation {
                            latText = String(format: "%.6f", loc.coordinate.latitude)
                            lngText = String(format: "%.6f", loc.coordinate.longitude)
                            errorMsg = nil
                        } else {
                            errorMsg = "موقعیت فعلی هنوز دریافت نشده؛ دوباره بزنید یا جستجو کنید."
                        }
                    } label: {
                        Label("استفاده از موقعیت فعلی من", systemImage: "location.fill")
                    }

                    HStack {
                        TextField("جستجوی آدرس...", text: $searchText)
                        Button("جستجو") {
                            runSearch()
                        }
                        .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                    }

                    if isSearching {
                        ProgressView()
                    }

                    ForEach(searchResults.prefix(5)) { res in
                        Button {
                            latText = String(format: "%.6f", res.latitude)
                            lngText = String(format: "%.6f", res.longitude)
                            if name.isEmpty { name = res.title }
                            searchResults = []
                        } label: {
                            VStack(alignment: .leading) {
                                Text(res.title).foregroundColor(.primary)
                                if !res.subtitle.isEmpty {
                                    Text(res.subtitle).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }

                    TextField("Latitude (مثلاً 35.8164)", text: $latText)
                        .keyboardType(.decimalPad)
                    TextField("Longitude (مثلاً 50.9133)", text: $lngText)
                        .keyboardType(.decimalPad)
                }

                if let errorMsg {
                    Text(errorMsg)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
            .navigationTitle(existing == nil ? "افزودن مکان" : "ویرایش مکان")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("لغو") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("ذخیره") {
                        save()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    aliasesText = existing.aliases.joined(separator: "، ")
                    latText = String(format: "%.6f", existing.latitude)
                    lngText = String(format: "%.6f", existing.longitude)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func runSearch() {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        errorMsg = nil
        Task {
            do {
                searchResults = try await PlaceSearchService.search(
                    query: q,
                    near: location.searchBiasCoordinate,
                    neshanApiKey: settings.neshanApiKey
                )
            } catch {
                errorMsg = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMsg = "نام مکان را وارد کنید."
            return
        }
        guard let lat = Double(latText.replacingOccurrences(of: ",", with: ".")),
              let lng = Double(lngText.replacingOccurrences(of: ",", with: ".")) else {
            errorMsg = "مختصات جغرافیایی معتبر وارد کنید."
            return
        }
        let aliases = aliasesText
            .replacingOccurrences(of: "،", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let place = SavedPlace(
            id: existing?.id ?? UUID(),
            name: cleanName,
            aliases: aliases,
            latitude: lat,
            longitude: lng
        )
        settings.upsertPlace(place)
        dismiss()
    }
}
