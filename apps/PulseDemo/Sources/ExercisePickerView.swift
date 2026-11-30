import SwiftUI

@MainActor
struct ExercisePickerView: View {
    let recents: [CatalogExercise]
    @Binding var favoriteIDs: Set<String>
    let existingIDs: Set<String>
    let onAdd: ([CatalogExercise]) -> Void
    let onCustom: (String, [CatalogExercise]) -> Void
    let onCancel: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var section: Section
    @State private var query = ""
    @State private var selectionOrder: [String] = []
    @State private var equipmentID: String?
    @State private var muscleID: String?
    @State private var sheet: PickerSheet?
    @FocusState private var searchFocused: Bool

    private enum Section: CaseIterable, Hashable {
        case recents, favorites, browse
        var title: String {
            switch self {
            case .recents: "Recent"
            case .favorites: "Favorites"
            case .browse: "Browse"
            }
        }
        var identifier: String {
            switch self {
            case .recents: "catalog-recents"
            case .favorites: "catalog-favorites"
            case .browse: "catalog-all"
            }
        }
    }

    private enum PickerSheet: String, Identifiable {
        case filters, selected
        var id: String { rawValue }
    }

    init(
        recents: [CatalogExercise], favoriteIDs: Binding<Set<String>>,
        existingIDs: Set<String> = [], onAdd: @escaping ([CatalogExercise]) -> Void,
        onCustom: @escaping (String, [CatalogExercise]) -> Void, onCancel: @escaping () -> Void
    ) {
        self.recents = recents
        _favoriteIDs = favoriteIDs
        self.existingIDs = existingIDs
        self.onAdd = onAdd
        self.onCustom = onCustom
        self.onCancel = onCancel
        _section = State(initialValue: recents.isEmpty ? .browse : .recents)
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedIDs: Set<String> { Set(selectionOrder).subtracting(existingIDs) }
    private var filterCount: Int { (equipmentID == nil ? 0 : 1) + (muscleID == nil ? 0 : 1) }

    private var selectedExercises: [CatalogExercise] {
        selectionOrder.filter { !existingIDs.contains($0) }.compactMap {
            ExerciseCatalog.exercise(id: $0)
        }
    }

    private var visibleExercises: [CatalogExercise] {
        let matches = ExerciseCatalog.search(
            trimmedQuery, equipmentID: equipmentID, muscleID: muscleID)
        switch section {
        case .browse: return matches
        case .favorites: return matches.filter { favoriteIDs.contains($0.id) }
        case .recents:
            let matchingIDs = Set(matches.map(\.id))
            var seen = Set<String>()
            return recents.filter { matchingIDs.contains($0.id) && seen.insert($0.id).inserted }
        }
    }

    private var filterDescription: String {
        let equipment = ExerciseCatalog.equipmentFacets.first { $0.id == equipmentID }?.name
        let muscle = ExerciseCatalog.muscleFacets.first { $0.id == muscleID }?.name
        return [equipment, muscle].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        let matches = visibleExercises
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 10)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    search
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 0) { sectionButtons }
                    } else {
                        HStack(spacing: 8) { sectionButtons }
                    }
                    filterControls
                    customButton
                    if ExerciseCatalog.loadError != nil {
                        catalogUnavailable
                    } else if matches.isEmpty {
                        emptyState
                    } else {
                        Text("\(matches.count) \(matches.count == 1 ? "exercise" : "exercises")")
                            .font(.subheadline)
                            .foregroundStyle(PulseTheme.muted)
                            .accessibilityIdentifier("catalog-result-count")
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { exercise in
                                exerciseRow(exercise)
                                PulseRule()
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: 660, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("catalog-scroll")
            footer
        }
        .background(PulseTheme.paper)
        .foregroundStyle(PulseTheme.ink)
        .tint(PulseTheme.ink)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { searchFocused = false }
                    .accessibilityIdentifier("keyboard-done")
            }
        }
        .sheet(item: $sheet) { current in
            Group {
                switch current {
                case .filters: filtersSheet
                case .selected: selectedSheet
                }
            }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: query) { old, new in
            if old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                section = .browse
            }
        }
        .onChange(of: existingIDs) { _, added in
            selectionOrder.removeAll { added.contains($0) }
        }
    }

    @ViewBuilder private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Spacer(); cancelButton
                }
                title
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                title
                Spacer(minLength: 8)
                cancelButton
            }
        }
    }

    private var title: some View {
        Text("Exercises")
            .font(.system(.title2, design: .serif, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("catalog-title")
    }

    private var cancelButton: some View {
        Button("Cancel") {
            searchFocused = false
            onCancel()
        }
        .font(.body.weight(.medium))
        .frame(minWidth: 44, minHeight: 44)
        .buttonStyle(.plain)
        .accessibilityIdentifier("catalog-cancel")
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(PulseTheme.muted).accessibilityHidden(true)
            TextField(
                "Search exercises", text: $query,
                prompt: Text("Search exercises").foregroundColor(PulseTheme.muted)
            )
            .font(.body)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($searchFocused)
            .onSubmit { searchFocused = false }
            .accessibilityLabel("Search exercises")
            .accessibilityIdentifier("catalog-search")
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PulseTheme.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("catalog-clear-search")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, query.isEmpty ? 13 : 2)
        .frame(minHeight: 48)
        .background(PulseTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PulseTheme.rule, lineWidth: 1))
    }

    @ViewBuilder private var sectionButtons: some View {
        ForEach(Section.allCases, id: \.self) { destination in
            let selected = section == destination
            Button {
                searchFocused = false
                section = destination
            } label: {
                HStack(spacing: 8) {
                    Text(destination.title)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .fixedSize(horizontal: false, vertical: true)
                    if dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 4)
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                }
                .foregroundStyle(selected ? PulseTheme.ink : PulseTheme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .background(
                    selected ? PulseTheme.surface : .clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(destination.identifier)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(selected ? "Selected" : "Not selected")
        }
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button {
                    searchFocused = false
                    sheet = .filters
                } label: {
                    Label(
                        filterCount == 0 ? "Filters" : "Filters (\(filterCount))",
                        systemImage: "line.3.horizontal.decrease"
                    )
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog-filters")
                .accessibilityValue(filterCount == 0 ? "None" : "\(filterCount) active")
                Spacer(minLength: 4)
                if filterCount > 0 {
                    Button("Clear", action: clearFilters)
                        .font(.subheadline.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear filters")
                        .accessibilityIdentifier("catalog-clear-filters")
                }
            }
            if filterCount > 0 {
                Text(filterDescription)
                    .font(.subheadline)
                    .foregroundStyle(PulseTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("catalog-filter-summary")
            }
        }
    }

    private var customButton: some View {
        Button {
            searchFocused = false
            onCustom(trimmedQuery, selectedExercises)
        } label: {
            Label(
                selectedExercises.isEmpty
                    ? "Add a custom exercise" : "Keep selection and add a custom exercise",
                systemImage: "plus"
            )
            .font(.subheadline.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("catalog-custom")
    }

    private func exerciseRow(_ exercise: CatalogExercise) -> some View {
        let selected = selectedIDs.contains(exercise.id)
        let added = existingIDs.contains(exercise.id)
        let favorite = favoriteIDs.contains(exercise.id)
        return HStack(alignment: .center, spacing: 8) {
            Button {
                searchFocused = false
                guard !added else { return }
                if selected {
                    selectionOrder.removeAll { $0 == exercise.id }
                } else {
                    selectionOrder.append(exercise.id)
                }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Group {
                            if let illustration = exercise.illustration {
                                Image(illustration)
                                    .renderingMode(.template)
                                    .resizable().scaledToFit()
                                    .foregroundStyle(PulseTheme.ink)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: 52, height: 52)
                        .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(exercise.name).font(.body.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(exercise.equipment).font(.subheadline)
                            .foregroundStyle(PulseTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if added {
                            Text("Added")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(PulseTheme.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(
                        systemName: added
                            ? "checkmark.circle" : selected ? "checkmark.circle.fill" : "circle"
                    )
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 28) : .title3)
                    .foregroundStyle(added ? PulseTheme.muted : PulseTheme.ink)
                    .accessibilityHidden(true)
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(added)
            .accessibilityLabel(exercise.name + ", " + exercise.equipment)
            .accessibilityIdentifier("catalog-pick-" + exercise.id)
            .accessibilityValue(added ? "Already added" : selected ? "Selected" : "Not selected")
            .accessibilityHint(
                added
                    ? "Already in this workout"
                    : selected ? "Remove from selection" : "Select exercise"
            )
            .accessibilityAddTraits(selected ? .isSelected : [])

            Button {
                searchFocused = false
                if favorite {
                    favoriteIDs.remove(exercise.id)
                } else {
                    favoriteIDs.insert(exercise.id)
                }
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(dynamicTypeSize.isAccessibilitySize ? .system(size: 28) : .body)
                    .frame(width: 44, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Favorite " + exercise.name)
            .accessibilityIdentifier("catalog-favorite-" + exercise.id)
            .accessibilityValue(favorite ? "Favorite" : "Not favorite")
        }
    }

    private var catalogUnavailable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Exercise catalog unavailable").font(.body.weight(.semibold))
                .accessibilityIdentifier("catalog-empty")
            Text("You can still add a custom exercise.").foregroundStyle(PulseTheme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 20)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !trimmedQuery.isEmpty {
                Text("No matches for “\(trimmedQuery)”").font(.body.weight(.semibold))
                    .accessibilityIdentifier("catalog-empty")
                Button("Clear search") {
                    query = ""
                    searchFocused = false
                }
                .frame(minHeight: 44)
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog-empty-clear-search")
            } else if filterCount > 0 {
                Text("No exercises match these filters.").font(.body.weight(.semibold))
                    .accessibilityIdentifier("catalog-empty")
                Button("Clear filters", action: clearFilters)
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("catalog-empty-clear-filters")
            } else if section == .favorites {
                Text("No favorites yet.").font(.body.weight(.semibold))
                    .accessibilityIdentifier("catalog-empty")
                Text("Star an exercise to keep it here.").foregroundStyle(PulseTheme.muted)
            } else if section == .recents {
                Text("No recent exercises yet.").font(.body.weight(.semibold))
                    .accessibilityIdentifier("catalog-empty")
                Text("Recorded catalog exercises appear here.").foregroundStyle(PulseTheme.muted)
            }
            if section != .browse {
                Button("Browse all exercises") {
                    query = ""
                    clearFilters()
                    section = .browse
                }
                .frame(minHeight: 44)
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog-empty-browse")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 20)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            PulseRule()
            if !selectedExercises.isEmpty {
                Button {
                    searchFocused = false
                    sheet = .selected
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(selectedExercises.count) selected")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: "chevron.up").accessibilityHidden(true)
                        } else {
                            Label("Review", systemImage: "chevron.up")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Review \(selectedExercises.count) selected exercises")
                .accessibilityIdentifier("catalog-selection")
                .padding(.horizontal, 20)
            }
            Button {
                searchFocused = false
                onAdd(selectedExercises)
            } label: {
                let count = selectedExercises.count
                Text(
                    count == 0
                        ? "Add exercises" : "Add \(count) \(count == 1 ? "exercise" : "exercises")")
            }
            .buttonStyle(PulsePrimaryButtonStyle())
            .disabled(selectedExercises.isEmpty)
            .accessibilityIdentifier("catalog-confirm")
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
        .background(PulseTheme.paper)
    }

    private var filtersSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    filterGroup(
                        "Equipment", prefix: "catalog-equipment",
                        facets: ExerciseCatalog.equipmentFacets,
                        selected: equipmentID
                    ) { equipmentID = $0 }
                    filterGroup(
                        "Muscle group", prefix: "catalog-muscle",
                        facets: ExerciseCatalog.muscleFacets,
                        selected: muscleID
                    ) { muscleID = $0 }
                }
                .padding(20)
            }
            .accessibilityIdentifier("catalog-filters-scroll")
            .background(PulseTheme.paper)
            .foregroundStyle(PulseTheme.ink)
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear", action: clearFilters)
                        .disabled(filterCount == 0)
                        .accessibilityIdentifier("catalog-filters-reset")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { sheet = nil }
                        .accessibilityIdentifier("catalog-filters-done")
                }
            }
        }
        .tint(PulseTheme.ink)
    }

    private func filterGroup(
        _ title: String, prefix: String, facets: [CatalogFacet], selected: String?,
        choose: @escaping (String?) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 12)
            filterOption(
                "Any \(title.lowercased())", id: prefix + "-all", selected: selected == nil
            ) { choose(nil) }
            ForEach(facets, id: \.id) { facet in
                filterOption(
                    facet.name, id: prefix + "-" + facet.id, selected: selected == facet.id
                ) { choose(facet.id) }
            }
        }
    }

    private func filterOption(
        _ name: String, id: String, selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(name).font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selectedSheet: some View {
        VStack(spacing: 0) {
            Text("Selected exercises")
                .font(PulseTheme.sectionTitle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .accessibilityAddTraits(.isHeader)
            PulseRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if selectedExercises.isEmpty {
                        Text("No exercises selected.")
                            .font(.body)
                            .padding(.vertical, 20)
                            .accessibilityIdentifier("catalog-selection-empty")
                    }
                    ForEach(selectedExercises, id: \.id) { exercise in
                        HStack(spacing: 12) {
                            Text(exercise.name).font(.body.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                selectionOrder.removeAll { $0 == exercise.id }
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(
                                        dynamicTypeSize.isAccessibilitySize
                                            ? .system(size: 28) : .title3
                                    )
                                    .frame(width: 44, height: 52)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove " + exercise.name)
                            .accessibilityIdentifier("catalog-remove-" + exercise.id)
                        }
                        .padding(.vertical, 14)
                        PulseRule()
                    }
                }
                .padding(20)
            }
            .accessibilityIdentifier("catalog-selection-scroll")
            PulseRule()
            HStack(spacing: 12) {
                Button("Clear") { selectionOrder.removeAll() }
                    .buttonStyle(PulseSecondaryButtonStyle())
                    .disabled(selectedExercises.isEmpty)
                    .accessibilityIdentifier("catalog-selection-clear")
                Button("Done") { sheet = nil }
                    .buttonStyle(PulsePrimaryButtonStyle())
                    .accessibilityIdentifier("catalog-selection-done")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(PulseTheme.paper)
        .foregroundStyle(PulseTheme.ink)
    }

    private func clearFilters() {
        searchFocused = false
        equipmentID = nil
        muscleID = nil
    }
}
