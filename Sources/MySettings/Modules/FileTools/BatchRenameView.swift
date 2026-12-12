import SwiftUI
import MySettingsKit

struct BatchRenameView: View {
    @State var files: [URL]
    @State private var rules = RenameRules()
    @State private var lastOperations: [RenameOperation] = []
    @State private var message: String?
    @State private var confirming = false

    private static let dateFormats = ["yyyy-MM-dd", "yyyy-MM-dd HH.mm", "dd.MM.yyyy", "yyyyMMdd_HHmmss", "d MMMM yyyy"]

    private var plan: [RenameItem] { BatchRenamer.plan(files, rules: rules) }

    var body: some View {
        let plan = self.plan
        let problems = plan.filter { $0.problem != nil }.count
        let changes = plan.filter { !$0.isUnchanged }.count

        HSplitView {
            rulesForm
                .frame(minWidth: 300, idealWidth: 320, maxWidth: 380)

            VStack(spacing: 0) {
                if files.isEmpty {
                    DropPlaceholder(text: "Yeniden adlandırılacak dosyaları buraya bırakın")
                } else {
                    Table(plan) {
                        TableColumn("Şu anki ad") { item in
                            Text(item.source.lastPathComponent).foregroundStyle(.secondary)
                        }
                        TableColumn("Yeni ad") { item in
                            if let problem = item.problem {
                                Label("\(item.newName) — \(problem.message)", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                            } else {
                                Text(item.newName).fontWeight(item.isUnchanged ? .regular : .semibold)
                            }
                        }
                    }
                }
                Divider()
                HStack {
                    Button("Dosya ekle…") { ToolLauncher.choose("Eklenecek dosyaları seçin") { add($0) } }
                    Button("Listeyi temizle") { files = []; lastOperations = [] }.disabled(files.isEmpty)
                    Spacer()
                    if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
                    else if problems > 0 { Text("\(problems) sorun").foregroundStyle(.red) }
                    else { Text("\(changes) / \(files.count) dosya değişecek").foregroundStyle(.secondary) }
                    Button("Geri al") { undo() }.disabled(lastOperations.isEmpty)
                    Button("Yeniden adlandır") { confirming = true }
                        .keyboardShortcut(.defaultAction)
                        .disabled(problems > 0 || changes == 0)
                }
                .padding(10)
            }
            .frame(minWidth: 420)
        }
        .acceptsFileDrop(add)
        .confirmationDialog("\(changes) dosya yeniden adlandırılsın mı?", isPresented: $confirming) {
            Button("Yeniden adlandır") { apply(plan) }
        } message: {
            Text("Dosyalar yerinde yeniden adlandırılır; \"Geri al\" ile eski adlara dönebilirsiniz.")
        }
    }

    private var rulesForm: some View {
        Form {
            Section("Bul ve değiştir") {
                TextField("Bul", text: $rules.find)
                TextField("Şununla değiştir", text: $rules.replace)
                Toggle("Büyük/küçük harfe duyarlı", isOn: $rules.caseSensitive)
            }
            Section("Numara ekle") {
                Toggle("Numara ekle", isOn: $rules.numbering)
                if rules.numbering {
                    Stepper("Başlangıç: \(rules.numberStart)", value: $rules.numberStart, in: 0...99_999)
                    Stepper("Artış: \(rules.numberStep)", value: $rules.numberStep, in: 1...1000)
                    Stepper("Basamak: \(rules.numberDigits)", value: $rules.numberDigits, in: 1...6)
                    positionPicker($rules.numberPosition)
                    TextField("Ayraç", text: $rules.numberSeparator)
                }
            }
            Section("Tarih ve saat ekle") {
                Toggle("Tarih ekle", isOn: $rules.dateStamp)
                if rules.dateStamp {
                    Picker("Tarih", selection: $rules.dateSource) {
                        Text("Değiştirilme").tag(RenameRules.DateSource.modified)
                        Text("Oluşturulma").tag(RenameRules.DateSource.created)
                        Text("Şu an").tag(RenameRules.DateSource.now)
                    }
                    Picker("Biçim", selection: $rules.dateFormat) {
                        ForEach(Self.dateFormats, id: \.self) { Text($0).tag($0) }
                    }
                    positionPicker($rules.datePosition)
                    TextField("Ayraç", text: $rules.dateSeparator)
                }
            }
            Section {
                Toggle("Uzantıyı değiştir", isOn: $rules.changeExtension)
                if rules.changeExtension {
                    TextField("Yeni uzantı (ör. jpg)", text: $rules.newExtension)
                }
            } header: {
                Text("Uzantı")
            } footer: {
                if rules.changeExtension {
                    Text("Yalnızca dosya adı değişir; içerik dönüştürülmez. Biçim değiştirmek için dönüştürme çarkını kullanın.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func positionPicker(_ binding: Binding<RenameRules.Position>) -> some View {
        Picker("Konum", selection: binding) {
            Text("Başa").tag(RenameRules.Position.prefix)
            Text("Sona").tag(RenameRules.Position.suffix)
        }
        .pickerStyle(.segmented)
    }

    private func add(_ urls: [URL]) {
        let existing = Set(files)
        files += urls.filter { !existing.contains($0) }
        message = nil
    }

    private func apply(_ plan: [RenameItem]) {
        do {
            let operations = try BatchRenamer.apply(plan)
            lastOperations = operations
            let renamed = Dictionary(uniqueKeysWithValues: operations.map { ($0.from, $0.to) })
            files = files.map { renamed[$0] ?? $0 }
            rules = RenameRules()
            message = "\(operations.count) dosya yeniden adlandırıldı."
        } catch {
            message = error.localizedDescription
        }
    }

    private func undo() {
        do {
            try BatchRenamer.undo(lastOperations)
            let restored = Dictionary(uniqueKeysWithValues: lastOperations.map { ($0.to, $0.from) })
            files = files.map { restored[$0] ?? $0 }
            message = "\(lastOperations.count) dosya eski adına döndürüldü."
            lastOperations = []
        } catch {
            message = error.localizedDescription
        }
    }
}
