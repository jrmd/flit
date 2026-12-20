import FlitCore
import SwiftUI

/// Native Liquid Glass form card for Stage-2 plugin input collection.
/// Renders `.text`, `.textarea`, `.select`, `.toggle`, and `.date` fields with inline required validation.
public struct PluginFormView: View {
    public static let popoverWidth: CGFloat = 500
    public static let popoverHeight: CGFloat = 340

    public static func preferredHeight(for form: PluginFormSpec) -> CGFloat {
        let headerHeight: CGFloat = (form.subtitle?.isEmpty == false) ? 62 : 48
        let footerHeight: CGFloat = 38
        let fieldsHeight = form.fields.reduce(CGFloat(28)) { partial, field in
            switch field.type {
            case .textarea: partial + 108
            case .toggle: partial + 38
            case .text, .select, .date: partial + 64
            }
        }
        let total = headerHeight + fieldsHeight + footerHeight + 2
        return min(400, max(220, total))
    }

    public static func defaultValues(for form: PluginFormSpec) -> [String: String] {
        var values: [String: String] = [:]
        for field in form.fields {
            switch field.type {
            case .text, .textarea:
                values[field.id] = field.defaultValue ?? ""
            case .select:
                if let def = field.defaultValue, !def.isEmpty {
                    values[field.id] = def
                } else {
                    values[field.id] = field.options?.first ?? ""
                }
            case .toggle:
                let raw = (field.defaultValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isOn = raw == "true" || raw == "1" || raw == "yes"
                values[field.id] = isOn ? "true" : "false"
            case .date:
                if let def = field.defaultValue, !def.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    values[field.id] = def.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    values[field.id] = formatISODate(Date())
                }
            }
        }
        return values
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var values: [String: String]
    @State private var validationErrors: [String: String] = [:]
    @FocusState private var focusedFieldID: String?

    public let form: PluginFormSpec
    public let onSubmit: ([String: String]) -> Void
    public let onCancel: () -> Void

    public init(
        form: PluginFormSpec,
        onSubmit: @escaping ([String: String]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.form = form
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        self._values = State(initialValue: Self.defaultValues(for: form))
    }

    public var body: some View {
        let palette = FlitPalette.forScheme(colorScheme)
        let cardHeight = Self.preferredHeight(for: form)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                BayerDitherView(style: .pillFocus, opacity: 0.4)
                    .frame(height: 58)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.0),
                                .init(color: .black.opacity(0.5), location: 0.65),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                headerRow(palette: palette)
            }

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(form.fields) { field in
                        fieldRow(field, palette: palette)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(palette.dropdownBorder)
                .frame(height: 1)

            footerBar(palette: palette)
                .frame(height: 38)
        }
        .frame(width: Self.popoverWidth, height: cardHeight)
        .background {
            ZStack {
                LiquidGlassSurface(cornerRadius: FlitMetrics.dropdownRadius)
                RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                    .fill(palette.dropdownBg)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FlitMetrics.dropdownRadius, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        }
        .overlay {
            SpecularTopHighlight(cornerRadius: FlitMetrics.dropdownRadius, color: palette.capsuleSpecular)
        }
        .shadow(
            color: palette.capsuleShadow,
            radius: 12,
            x: 0,
            y: 6
        )
        .onAppear {
            focusedFieldID = form.fields.first(where: { $0.type == .text || $0.type == .textarea })?.id
        }
        .onChange(of: form) { _, newForm in
            values = Self.defaultValues(for: newForm)
            validationErrors = [:]
            focusedFieldID = newForm.fields.first(where: { $0.type == .text || $0.type == .textarea })?.id
        }
    }

    // MARK: - Header

    private func headerRow(palette: FlitPalette) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(form.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                if let subtitle = form.subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Fields

    @ViewBuilder
    private func fieldRow(_ field: PluginFormField, palette: FlitPalette) -> some View {
        let errorMessage = validationErrors[field.id]

        VStack(alignment: .leading, spacing: 5) {
            if field.type != .toggle {
                HStack(spacing: 3) {
                    Text(field.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)

                    if field.required {
                        Text("*")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.red.opacity(0.85))
                    }
                }
            }

            switch field.type {
            case .text:
                TextField(
                    field.placeholder ?? "",
                    text: stringBinding(for: field.id)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(palette.inkPrimary)
                .focused($focusedFieldID, equals: field.id)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.pillLockedBg.opacity(0.75))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            fieldBorderColor(for: field.id, hasError: errorMessage != nil, palette: palette),
                            lineWidth: 1
                        )
                }

            case .textarea:
                ZStack(alignment: .topLeading) {
                    if (values[field.id] ?? "").isEmpty,
                       let placeholder = field.placeholder,
                       !placeholder.isEmpty {
                        Text(placeholder)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(palette.inkMuted)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: stringBinding(for: field.id))
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(palette.inkPrimary)
                        .scrollContentBackground(.hidden)
                        .focused($focusedFieldID, equals: field.id)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                }
                .frame(height: 76)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.pillLockedBg.opacity(0.75))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            fieldBorderColor(for: field.id, hasError: errorMessage != nil, palette: palette),
                            lineWidth: 1
                        )
                }

            case .select:
                let options = field.options ?? []
                Picker(field.label, selection: stringBinding(for: field.id)) {
                    ForEach(options, id: \.self) { option in
                        Text(option).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.pillLockedBg.opacity(0.75))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            fieldBorderColor(for: field.id, hasError: errorMessage != nil, palette: palette),
                            lineWidth: 1
                        )
                }

            case .toggle:
                HStack(spacing: 10) {
                    Text(field.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    Toggle(field.label, isOn: boolBinding(for: field.id))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.pillLockedBg.opacity(0.45))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.pillLockedBorder, lineWidth: 1)
                }

            case .date:
                HStack {
                    DatePicker(
                        field.label,
                        selection: dateBinding(for: field.id),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .datePickerStyle(.field)

                    Spacer()

                    Text(values[field.id] ?? Self.formatISODate(Date()))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.inkMuted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.pillLockedBg.opacity(0.75))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            fieldBorderColor(for: field.id, hasError: errorMessage != nil, palette: palette),
                            lineWidth: 1
                        )
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.red.opacity(0.9))
            }
        }
    }

    private func fieldBorderColor(for fieldID: String, hasError: Bool, palette: FlitPalette) -> Color {
        if hasError {
            return Color.red.opacity(0.7)
        }
        if focusedFieldID == fieldID {
            return palette.pillFocusBorder
        }
        return palette.pillLockedBorder
    }

    // MARK: - Footer

    private func footerBar(palette: FlitPalette) -> some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                HStack(spacing: 4) {
                    Text("Esc")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(palette.badgeBg)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(palette.badgeBorder, lineWidth: 1)
                        }

                    Text("Cancel")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(palette.inkMuted)
                }
            }
            .buttonStyle(.plain)
            .help("Cancel (Esc)")

            Spacer(minLength: 8)

            Button(action: validateAndSubmit) {
                HStack(spacing: 6) {
                    Text("⌘⏎")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .fill(palette.badgeBg)
                        }

                    Text(form.submitLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 4.5)
                .background {
                    Capsule(style: .continuous)
                        .fill(palette.badgeReadyBg)
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.badgeReadyBorder, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .help("\(form.submitLabel) (⌘⏎)")
        }
        .padding(.horizontal, 14)
    }

    // MARK: - Bindings & Validation

    private func stringBinding(for fieldID: String) -> Binding<String> {
        Binding(
            get: { values[fieldID] ?? "" },
            set: { newValue in
                values[fieldID] = newValue
                if validationErrors[fieldID] != nil {
                    validationErrors.removeValue(forKey: fieldID)
                }
            }
        )
    }

    private func boolBinding(for fieldID: String) -> Binding<Bool> {
        Binding(
            get: {
                let raw = (values[fieldID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return raw == "true" || raw == "1" || raw == "yes"
            },
            set: { newValue in
                values[fieldID] = newValue ? "true" : "false"
                if validationErrors[fieldID] != nil {
                    validationErrors.removeValue(forKey: fieldID)
                }
            }
        )
    }

    private func dateBinding(for fieldID: String) -> Binding<Date> {
        Binding(
            get: {
                guard let raw = values[fieldID], let parsed = Self.parseISODate(raw) else {
                    return Date()
                }
                return parsed
            },
            set: { newDate in
                values[fieldID] = Self.formatISODate(newDate)
                if validationErrors[fieldID] != nil {
                    validationErrors.removeValue(forKey: fieldID)
                }
            }
        )
    }

    private func validateAndSubmit() {
        var errors: [String: String] = [:]
        var submitted = Self.defaultValues(for: form)

        for field in form.fields {
            let current = values[field.id] ?? submitted[field.id] ?? ""
            submitted[field.id] = current

            if field.required {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    errors[field.id] = "\(field.label) is required"
                }
            }
        }

        if !errors.isEmpty {
            validationErrors = errors
            focusedFieldID = form.fields.first(where: { errors[$0.id] != nil })?.id
            return
        }

        validationErrors = [:]
        onSubmit(submitted)
    }

    private static func formatISODate(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func parseISODate(_ string: String) -> Date? {
        let parts = string.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = year
        components.month = month
        components.day = day
        return components.date
    }
}
