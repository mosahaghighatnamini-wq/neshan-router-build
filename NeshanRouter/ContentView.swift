import SwiftUI

struct ContentView: View {
    @ObservedObject var vm = RouterViewModel.shared
    @ObservedObject var recorder = RouterViewModel.shared.recorder
    @ObservedObject var settings = AppSettingsStore.shared
    @FocusState private var textFocused: Bool
    @State private var showSavedPlaces = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // Origin chip
                HStack {
                    Label(
                        vm.activeOrigin.map { "مبدأ: \($0.name)" } ?? "مبدأ: موقعیت فعلی گوشی",
                        systemImage: vm.activeOrigin == nil ? "location.fill" : "mappin.and.ellipse"
                    )
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.12))
                    .foregroundColor(.blue)
                    .clipShape(Capsule())

                    Spacer()

                    Text(settings.defaultVehicle.titleFa)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal)

                // STT Setup notice when no key configured
                if !settings.hasSTTKey {
                    Button {
                        showSettings = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "key.fill")
                                .foregroundColor(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("فعال‌سازی صوت فارسی")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Text("iOS زبان فارسی را بومی ندارد؛ برای فرمان صوتی یک‌ضرب، کلید xAI یا OpenAI را در تنظیمات وارد کنید.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "chevron.left")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(12)
                        .background(Color.orange.opacity(0.12))
                        .cornerRadius(12)
                    }
                    .padding(.horizontal)
                }

                // Main voice / status area
                mainStageView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Manual text fallback bar
                HStack(spacing: 8) {
                    TextField("مثلاً: از خونه می‌خوام برم میدان آزادی", text: $vm.manualQuery)
                        .textFieldStyle(.roundedBorder)
                        .focused($textFocused)
                        .submitLabel(.go)
                        .onSubmit {
                            vm.submitManualQuery()
                        }

                    Button {
                        textFocused = false
                        vm.submitManualQuery()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(.blue)
                    }
                    .disabled(vm.manualQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal)
                .padding(.bottom, 10)
            }
            .navigationTitle("مسیریاب نشان")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSavedPlaces = true
                    } label: {
                        Label("مکان‌ها", systemImage: "bookmark.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Label("تنظیمات", systemImage: "gearshape.fill")
                    }
                }
            }
            .sheet(isPresented: $showSavedPlaces) {
                SavedPlacesView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .onChange(of: vm.shouldFocusTextField) { _, shouldFocus in
                if shouldFocus {
                    textFocused = true
                    vm.shouldFocusTextField = false
                }
            }
        }
    }

    @ViewBuilder
    private var mainStageView: some View {
        switch vm.phase {
        case .idle:
            VStack(spacing: 18) {
                voiceButton(active: false)
                Text("بگویید: «می‌خوام برم میدان آزادی»\nیا «از خونه برم بانک سامان جهانشهر»")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

        case .listening:
            VStack(spacing: 18) {
                voiceButton(active: true)
                Text("در حال شنیدن... صحبت کنید")
                    .font(.headline)
                    .foregroundColor(.red)
                Text("بعد از مکث کوتاه خودکار ارسال می‌شود، یا برای توقف ضربه بزنید")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Button("لغو") {
                    vm.cancelListening()
                }
                .foregroundColor(.secondary)
            }

        case .transcribing:
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.4)
                Text("در حال تبدیل صدا به متن فارسی...")
                    .font(.headline)
            }

        case .correcting(let q):
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.4)
                Text("اصلاح هوشمند متن...")
                    .font(.headline)
                Text("«\(q)»")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

        case .searching(let q):
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.4)
                Text("جستجوی «\(q)»...")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

        case .launching(let dest):
            VStack(spacing: 14) {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 48))
                    .foregroundColor(.green)
                Text("در حال باز کردن نشان به سمت «\(dest)»...")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Button("جستجوی جدید") {
                    vm.phase = .idle
                }
                .buttonStyle(.bordered)
            }

        case .choosing(let results):
            VStack(alignment: .leading, spacing: 8) {
                if !vm.correctedQuery.isEmpty && vm.correctedQuery != vm.lastTranscript {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundColor(.purple)
                        Text("برداشت هوشمند: «\(vm.correctedQuery)»")
                            .font(.caption)
                            .foregroundColor(.purple)
                            .lineLimit(2)
                    }
                    .padding(.horizontal)
                }

                HStack {
                    Text("نزدیک‌ترین نتایج — انتخاب کنید:")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("تلاش مجدد") {
                        vm.startVoiceOrFocusText()
                    }
                    .font(.caption)
                }
                .padding(.horizontal)

                List(results) { item in
                    Button {
                        vm.selectResult(item)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.title)
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                    if item.source == "ذخیره‌شده" || item.source == "اخیر" {
                                        Text(item.source)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(item.source == "ذخیره‌شده" ? Color.green.opacity(0.15) : Color.purple.opacity(0.15))
                                            .foregroundColor(item.source == "ذخیره‌شده" ? .green : .purple)
                                            .clipShape(Capsule())
                                    }
                                }
                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            if let km = item.distanceKm {
                                Text(String(format: "%.1f km", km))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.blue)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.plain)
            }

        case .error(let msg):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 42))
                    .foregroundColor(.orange)
                Text(msg)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                voiceButton(active: false)
            }
        }
    }

    private func voiceButton(active: Bool) -> some View {
        Button {
            if active {
                vm.stopVoiceAndProcess()
            } else {
                vm.startVoiceListening()
            }
        } label: {
            ZStack {
                if active {
                    Circle()
                        .fill(Color.red.opacity(0.22))
                        .frame(width: 112 + CGFloat(recorder.audioLevel * 48), height: 112 + CGFloat(recorder.audioLevel * 48))
                        .animation(.easeOut(duration: 0.1), value: recorder.audioLevel)
                }
                Circle()
                    .fill(active ? Color.red : Color.blue)
                    .frame(width: 96, height: 96)
                    .shadow(color: (active ? Color.red : Color.blue).opacity(0.35), radius: 10, y: 4)
                Image(systemName: active ? "stop.fill" : "mic.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }
}
