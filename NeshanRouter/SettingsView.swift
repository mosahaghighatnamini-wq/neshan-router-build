import SwiftUI
import CoreLocation

struct SettingsView: View {
    @ObservedObject var settings = AppSettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var neshanInstalled = NeshanLauncher.isNeshanInstalled()
    @State private var testMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("رفتار اپ") {
                    Toggle("شروع خودکار شنیدن هنگام باز شدن اپ", isOn: $settings.autoListenOnLaunch)
                    Picker("وسیله نقلیه پیش‌فرض", selection: $settings.defaultVehicle) {
                        ForEach(VehicleType.allCases) { v in
                            Text(v.titleFa).tag(v)
                        }
                    }
                }

                Section(header: Text("تبدیل صدای فارسی به متن (STT)"),
                        footer: Text("کلید فقط در Keychain گوشی ذخیره می‌شود. به دلیل نبود پشتیبانی بومی فارسی در iOS، از سرویس ابری استفاده می‌شود.")) {
                    Picker("سرویس‌دهنده", selection: $settings.sttProvider) {
                        ForEach(STTProvider.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    SecureField("API Key (مثلاً کلید xAI یا OpenAI)", text: $settings.sttApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("آدرس سفارشی (اختیاری: \(settings.sttProvider.defaultEndpoint))", text: $settings.sttCustomEndpoint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("مدل سفارشی (اختیاری: \(settings.sttProvider.defaultModel))", text: $settings.sttCustomModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section(header: Text("جستجوی مکان (اختیاری: کلید نشان)"),
                        footer: Text("بدون کلید از OpenStreetMap Nominatim استفاده می‌شود. وارد کردن Neshan API Key کیفیت جستجوی کسب‌وکارها و کوچه‌های ایران را بهتر می‌کند.")) {
                    SecureField("Neshan Api-Key (اختیاری)", text: $settings.neshanApiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("تست لینک مستقیم نشان (Deep Link)") {
                    HStack {
                        Text("وضعیت اپلیکیشن نشان روی گوشی")
                        Spacer()
                        Text(neshanInstalled ? "نصب شده" : "یافت نشد")
                            .foregroundColor(neshanInstalled ? .green : .red)
                            .fontWeight(.semibold)
                    }

                    Button("۱) تست فقط مقصد (میدان آزادی)") {
                        NeshanLauncher.openRoute(
                            origin: nil,
                            destination: CLLocationCoordinate2D(latitude: 35.6997, longitude: 51.3380),
                            vehicle: settings.defaultVehicle
                        ) { ok in
                            testMessage = ok ? "درخواست باز کردن نشان ارسال شد." : "باز کردن نشان ناموفق بود."
                        }
                    }

                    Button("۲) تست مبدأ + مقصد (مهرشهر کرج ← میدان آزادی)") {
                        NeshanLauncher.openRoute(
                            origin: CLLocationCoordinate2D(latitude: 35.8164, longitude: 50.9133),
                            destination: CLLocationCoordinate2D(latitude: 35.6997, longitude: 51.3380),
                            vehicle: settings.defaultVehicle
                        ) { ok in
                            testMessage = ok ? "درخواست مسیر مهرشهر به آزادی ارسال شد." : "باز کردن نشان ناموفق بود."
                        }
                    }

                    if let testMessage {
                        Text(testMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("تنظیمات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("تمام") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                neshanInstalled = NeshanLauncher.isNeshanInstalled()
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
