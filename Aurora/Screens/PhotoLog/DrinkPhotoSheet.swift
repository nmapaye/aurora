import AuroraCore
import PhotosUI
import SwiftUI

/// Photo logging: take or choose a photo, Apple's on-device frameworks read
/// it, Aurora matches the bundled caffeine database (USDA, plus the maker's
/// own website or label for named brands), and the person
/// confirms or edits a card before Save. Nothing is saved automatically and
/// the photo is never stored, uploaded or kept after this sheet closes.
struct DrinkPhotoSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(AssistantModel.self) private var assistant
    @Environment(\.dismiss) private var dismiss

    private enum Phase { case pick, reading, review }
    @State private var phase: Phase = .pick
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var image: UIImage?
    /// Review card and Save state; the only write is `flow.save`.
    @State private var flow = DrinkPhotoSheetFlow()
    private var card: DrinkPhotoConfirmation? { flow.card }
    @State private var search = ""
    @State private var typing = false
    @State private var typedText = ""
    @State private var failure: String?
    @State private var analysis: Task<Void, Never>?
    @FocusState private var amountFocused: Bool

    private let db = CaffeineDatabase.bundled
    /// A typed drink to choose without a photo ("I had a Red Bull").
    var typed: LocalDrinkUnderstanding.DatabaseLookup? = nil
    #if DEBUG
    /// Synthetic observation for Design Gallery & UI review previews.
    var previewObservation: DrinkPhotoObservation? = nil
    #endif

    var body: some View {
        NavigationStack {
            Group {
                if db == nil {
                    unavailable("Aurora's caffeine database couldn't be read. Use Log caffeine to enter the amount yourself.")
                } else {
                    switch phase {
                    case .pick: pickView
                    case .reading: readingView
                    case .review: reviewForm
                    }
                }
            }
            .background(Palette.modalBackground)
            .navigationTitle(typed == nil ? "Log from Photo" : typed?.replacing == nil ? "Log Drink" : "Change Drink")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }.accessibilityIdentifier("photo-log-cancel")
                }
                if phase == .review {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }
                            .disabled(currentDraft == nil || flow.saved)
                            .accessibilityIdentifier("photo-log-save")
                    }
                }
                if amountFocused {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { amountFocused = false }
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .fullScreenCover(isPresented: $showCamera) {
            CameraCapture { captured in
                showCamera = false
                if let captured { begin(captured) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                // Loaded into memory only; PhotosPicker runs out of process
                // and needs no photo-library permission.
                if let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data) { begin(picked, imageData: data) }
                else { failure = "That photo couldn't be opened. Try another one." }
                pickerItem = nil
            }
        }
        .onAppear {
            if let typed, let db, phase == .pick {
                app.tick()
                flow.reviewTyped(typed, db: db)
                phase = .review
            }
            #if DEBUG
            if let previewObservation, let db, phase == .pick {
                app.tick()
                flow.review(previewObservation, db: db, now: app.now)
                phase = .review
            }
            #endif
        }
        .onDisappear { analysis?.cancel(); image = nil; flow.close() }
    }

    // MARK: Phases

    private var pickView: some View {
        VStack(spacing: Metrics.md) {
            Image(systemName: "camera.viewfinder").font(.system(size: 48)).foregroundStyle(Palette.tint).accessibilityHidden(true)
            Text("Photograph the can, bottle or cup label.")
                .font(.callout).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: {
                    Label("Take Photo", systemImage: "camera").frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget)
                }
                .buttonStyle(.borderedProminent).tint(Palette.primaryButton)
                .accessibilityIdentifier("photo-log-camera")
            }
            PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                Label("Choose Photo", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(.bordered).tint(Palette.tint)
            .accessibilityIdentifier("photo-log-library")
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(StatusTone.error.foreground)
            }
            Spacer()
        }
        .padding(Metrics.lg)
    }

    private var readingView: some View {
        VStack(spacing: Metrics.md) {
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 220).clipShape(RoundedRectangle(cornerRadius: Metrics.heroRadius)) }
            ProgressView("Reading the photo on this device…")
            Spacer()
        }
        .padding(Metrics.lg)
    }

    @ViewBuilder private var reviewForm: some View {
        if let db, let card {
            Form {
                if let image {
                    Section {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 160).frame(maxWidth: .infinity)
                            .accessibilityLabel("Your drink photo.")
                    }
                }
                if card.manualName != nil { manualSection(card) } else { drinkSection(card, db: db) }
                if card.entry != nil { servingSection(card, db: db) }
                amountSection(card, db: db)
                Section("Time") {
                    DatePicker("Time", selection: Binding(
                        get: { Date(timeIntervalSince1970: card.timestamp / 1000) },
                        set: { date in let at = (date.timeIntervalSince1970 * 1000).rounded(); flow.edit { c in c.timestamp = at } }
                    ), in: ...Date.now, displayedComponents: [.date, .hourAndMinute])
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(StatusTone.error.foreground) }
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private func drinkSection(_ card: DrinkPhotoConfirmation, db: CaffeineDatabase) -> some View {
        Section {
            ForEach(card.candidates) { candidate in
                selectableRow(candidate.entry.displayName,
                              subtitle: DrinkPhotoConfirmation.candidateDetail(for: candidate, db: db),
                              detail: nil,
                              selected: card.entry?.id == candidate.entry.id) {
                    flow.edit { c in c.select(candidate.entry) }; typing = false; typedText = ""
                }
                .accessibilityIdentifier("photo-log-candidate-\(candidate.entry.id)")
            }
            TextField(CaffeineSearchScope.caffeineCatalog.prompt, text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("photo-log-search")
            Text(CaffeineSearchScope.caffeineCatalog.scopeNotice)
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
            if !search.trimmingCharacters(in: .whitespaces).isEmpty {
                let results = DrinkPhotoMatcher.search(search, in: db)
                if results.isEmpty { Text(DrinkPhotoConfirmation.notInDatabaseTitle).foregroundStyle(Palette.textSecondary).accessibilityIdentifier("photo-log-search-not-found") }
                ForEach(results) { result in
                    selectableRow(result.entry.displayName,
                                  subtitle: DrinkPhotoConfirmation.candidateDetail(for: result, db: db),
                                  detail: nil,
                                  selected: card.entry?.id == result.entry.id) {
                        flow.edit { c in c.select(result.entry) }; search = ""; typing = false; typedText = ""
                    }
                }
            }
            Button("Enter It Yourself") { startManualEntry() }
                .frame(minHeight: Metrics.minimumTouchTarget)
                .accessibilityIdentifier("photo-log-enter-manually")
        } header: {
            Text(card.isNotInDatabase ? DrinkPhotoConfirmation.notInDatabaseTitle : "Drink")
                .accessibilityIdentifier(card.isNotInDatabase ? "photo-log-not-in-database" : "photo-log-drink")
        } footer: {
            if card.entry == nil {
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    if let ambiguity = card.ambiguityNotice {
                        Label(ambiguity, systemImage: StatusTone.warning.symbol)
                            .foregroundStyle(StatusTone.warning.foreground)
                            .accessibilityIdentifier("photo-log-ambiguity")
                    } else if let ask = card.clarification(db: db) {
                        Text(ask)
                    }
                }
            }
        }
    }

    /// A drink the database doesn't have: the person names it and types the
    /// amount. "Search the Database" returns to the matches.
    private func manualSection(_ card: DrinkPhotoConfirmation) -> some View {
        Section {
            TextField("Drink Name", text: Binding(get: { card.manualName ?? "" }, set: { text in flow.edit { c in c.name(text) } }))
                .accessibilityIdentifier("photo-log-manual-name")
            Button("Search the Database") { leaveManualEntry() }
                .frame(minHeight: Metrics.minimumTouchTarget)
        } header: { Text(DrinkPhotoConfirmation.notInDatabaseTitle).accessibilityIdentifier("photo-log-not-in-database") } footer: {
            Text(DrinkPhotoConfirmation.manualEntryLine).accessibilityIdentifier("photo-log-manual-line")
        }
    }

    private func servingSection(_ card: DrinkPhotoConfirmation, db: CaffeineDatabase) -> some View {
        Section {
            if let entry = card.entry {
                ForEach(Array(card.usableLabelVolumes.enumerated()), id: \.offset) { _, volume in
                    let mg = db.mg(for: entry, volume: volume)
                    selectableRow("\(volume.label) · From Label", detail: mg.map { "\($0) mg" },
                                  selected: card.serving == .label(volume)) { flow.edit { c in c.choose(.label(volume)) }; typing = false }
                }
                ForEach(Array(entry.servings.enumerated()), id: \.offset) { index, serving in
                    selectableRow(DrinkPhotoConfirmation.titleCase(serving.label), detail: "\(serving.mg) mg", selected: card.serving == .listed(index)) {
                        flow.edit { c in c.choose(.listed(index)) }; typing = false
                    }
                }
                if entry.servings.isEmpty && card.usableLabelVolumes.isEmpty {
                    Text("This entry lists no serving size. Enter the amount below.").foregroundStyle(Palette.textSecondary)
                }
            }
        } header: { Text("Size") }
    }

    private func amountSection(_ card: DrinkPhotoConfirmation, db: CaffeineDatabase) -> some View {
        Section {
            if let amount = card.amount(db: db), !typing {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(amount.mg) mg").font(.title2.monospacedDigit().weight(.semibold)).accessibilityIdentifier("photo-log-mg")
                    Spacer()
                    Button("Edit") { typedText = String(amount.mg); typing = true; flow.edit { c in c.type(mg: typedText) }; amountFocused = true }
                }
            } else if typing || card.entry != nil || card.manualName != nil {
                HStack {
                    TextField("Amount", text: Binding(get: { typedText }, set: { text in typedText = text; flow.edit { c in c.type(mg: text) } }))
                        .keyboardType(.numberPad).focused($amountFocused).font(.title2.monospacedDigit())
                        .accessibilityLabel("Amount, milligrams").accessibilityIdentifier("photo-log-amount")
                    Text("mg").foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
                }
                if typing, card.manualName == nil {
                    Button("Use Database Amount") { typing = false; typedText = ""; flow.edit { c in c.clearTypedAmount() } }
                }
            }
        } header: { Text("Caffeine") } footer: {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                // One short line (source and serving); the full source, FDC id or
                // page, dates, credit and links stay behind (i).
                if let amount = card.amount(db: db) {
                    HStack(spacing: Metrics.xs) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(amount.summary).accessibilityIdentifier("photo-log-source-summary")
                            if let variantMarket = card.entry?.variantMarketLabel {
                                Text(variantMarket).font(Typography.source).foregroundStyle(Palette.textSecondary)
                                    .accessibilityIdentifier("photo-log-variant-market")
                            }
                        }
                        if let info = card.sourceInfo(db: db) { SourceCreditButton(credit: info) }
                    }
                } else if let info = card.sourceInfo(db: db) {
                    SourceCreditButton(credit: info)
                }
                if card.entry != nil || card.manualName != nil, let ask = card.clarification(db: db) { Text(ask) }
            }
        }
    }

    private func selectableRow(_ title: String, subtitle: String? = nil, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { Haptics.selection(); action() }) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(Typography.source).foregroundStyle(Palette.textSecondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if let detail { Text(detail).foregroundStyle(Palette.textSecondary).monospacedDigit() }
                if selected { Image(systemName: "checkmark").foregroundStyle(Palette.tint).accessibilityHidden(true) }
            }
            .frame(minHeight: Metrics.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func unavailable(_ message: String) -> some View {
        VStack { Text(message).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center).padding(Metrics.lg); Spacer() }
    }

    // MARK: Actions

    private func begin(_ picked: UIImage, imageData: Data? = nil) {
        guard let db else { return }
        failure = nil
        image = picked
        phase = .reading
        analysis?.cancel()
        analysis = Task {
            let observation: DrinkPhotoObservation
            if let imageData {
                observation = await DrinkPhotoAnalyzer.analyze(imageData: imageData, db: db)
            } else {
                observation = await DrinkPhotoAnalyzer.analyze(picked, db: db)
            }
            guard !Task.isCancelled else { return }
            app.tick()
            flow.review(observation, db: db, now: app.now)
            phase = .review
        }
    }

    private func startManualEntry() {
        flow.edit { $0.enterManually() }; search = ""
        typedText = ""; typing = true; amountFocused = false
    }
    private func leaveManualEntry() {
        flow.edit { $0.leaveManualEntry() }; typing = false; typedText = ""
    }

    private var currentDraft: CustomDoseDraft? { flow.draft(db: db, now: app.now) }

    /// Save is the only write. The conversation then shows the standard
    /// "Caffeine saved" card with Undo for this entry.
    private func save() {
        switch flow.save(db: db, assistant: assistant, app: app) {
        case .alreadySaved: return
        case .problem(let problem): failure = problem
        // The saved card's badge gives the success haptic.
        case .saved: close()
        }
    }

    private func close() {
        analysis?.cancel()
        image = nil; flow.close()
        dismiss()
    }
}

/// The (i) button under the amount. The amount's source line, the credit and
/// the source link stay hidden until tapped.
private struct SourceCreditButton: View {
    let credit: CaffeineDatabase.Credit
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label(credit.title, systemImage: "info.circle").labelStyle(.iconOnly)
                .frame(minWidth: Metrics.minimumTouchTarget, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Palette.tint)
        .accessibilityLabel(credit.title)
        .accessibilityIdentifier("photo-log-source-info")
        .popover(isPresented: $showing) {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sm) {
                    Text(credit.title).font(.headline)
                    ForEach(credit.lines, id: \.self) { Text($0).font(.callout).foregroundStyle(Palette.textSecondary) }
                    ForEach(credit.links, id: \.url) { link in
                        if let url = URL(string: link.url) {
                            Link(link.title, destination: url).frame(minHeight: Metrics.minimumTouchTarget)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(Metrics.lg)
            }
            .frame(idealWidth: 340)
            .presentationCompactAdaptation(.popover)
            .accessibilityIdentifier("photo-log-source-credit")
        }
    }
}

/// The system camera. Camera permission is asked by iOS the first time this
/// opens, never earlier. The captured photo is returned in memory only and is
/// not written to the photo library.
private struct CameraCapture: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}
