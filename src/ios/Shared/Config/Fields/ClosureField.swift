import Foundation

/// Hand-rolled field.
struct ClosureField: ConfigField {
    let path: String
    let displayName: String
    let description: String
    let valueSchema: ConfigValueSchema
    var access: ConfigAccess = .readwrite
    var risk: ConfigRisk = .normal
    var revertable: Bool = true
    /// Required (no default) - see ConfigField.readable.
    let readable: ConfigReadable

    let reader: @MainActor () throws -> ConfigValue
    let writer: @MainActor (ConfigValue) throws -> Void
    /// Optional: map an accepted input shape to the stored one before validation (see
    /// ConfigField.normalizeForWrite).
    var normalizer: ((ConfigValue) throws -> ConfigValue)? = nil
    /// Optional: invariants beyond the schema, checked before the confirmation sheet (see
    /// ConfigField.validateForWrite).
    var validator: ((ConfigValue) throws -> Void)? = nil

    @MainActor func read() throws -> ConfigValue {
        try reader()
    }
    @MainActor func write(_ value: ConfigValue) throws {
        let value = try normalizeForWrite(value)
        try validateForWrite(value)
        try writer(value)
    }
    func normalizeForWrite(_ value: ConfigValue) throws -> ConfigValue {
        try normalizer?(value) ?? value
    }
    func validateForWrite(_ value: ConfigValue) throws {
        try valueSchema.validate(value)
        try validator?(value)
    }
}

/// A read-only field.
struct ReadOnlyField: ConfigField {
    let path: String
    let displayName: String
    let description: String
    let valueSchema: ConfigValueSchema
    var access: ConfigAccess = .readonly
    var risk: ConfigRisk = .normal
    var revertable: Bool { false }
    var readable: ConfigReadable { .notWritable }
    let reader: @MainActor () throws -> ConfigValue

    @MainActor func read() throws -> ConfigValue { try reader() }
    @MainActor func write(_ value: ConfigValue) throws {
        throw ConfigError.permissionDenied(reason: "Read-only")
    }
}

/// A field that exists purely to be hidden.
struct HiddenField: ConfigField {
    let path: String
    let displayName: String
    let description: String
    let valueSchema: ConfigValueSchema = .json
    var access: ConfigAccess { .hidden }
    var risk: ConfigRisk { .destructive }
    var revertable: Bool { false }
    var readable: ConfigReadable { .notWritable }
    let reason: String

    @MainActor func read() throws -> ConfigValue {
        throw ConfigError.permissionDenied(reason: reason)
    }
    @MainActor func write(_ value: ConfigValue) throws {
        throw ConfigError.permissionDenied(reason: reason)
    }
}

/// Wraps a real field's registration for a feature that does not exist on this device / OS version
/// (iCloud Sync on iOS 16, Live Activity on unsupported hardware).
struct UnavailableField: ConfigField {
    let base: ConfigField
    let reason: String

    var path: String { base.path }
    var displayName: String { base.displayName }
    var description: String { "\(base.description) UNAVAILABLE on this device: \(reason)" }
    var valueSchema: ConfigValueSchema { base.valueSchema }
    var access: ConfigAccess { base.access }
    var risk: ConfigRisk { base.risk }
    var revertable: Bool { false }
    var readable: ConfigReadable { base.readable }
    var unavailableReason: String? { reason }

    @MainActor func read() throws -> ConfigValue {
        throw ConfigError.permissionDenied(reason: reason)
    }
    @MainActor func write(_ value: ConfigValue) throws {
        throw ConfigError.permissionDenied(reason: reason)
    }
}

/// A field that can be WRITTEN but never READ - used for credentials the user may supply.
struct WriteOnlySecretField: ConfigField {
    let path: String
    let displayName: String
    let description: String
    let valueSchema: ConfigValueSchema = .string(maxLength: 4096)
    var access: ConfigAccess { .readwrite }
    var risk: ConfigRisk { .sensitive }
    var revertable: Bool { false }
    /// Never renders the value; a `$$VAR` reference names the variable only.
    var readable: ConfigReadable { ConfigReadable(.secret) }
    let readDenyReason: String
    let writer: @MainActor (ConfigValue) throws -> Void

    @MainActor func read() throws -> ConfigValue {
        throw ConfigError.permissionDenied(reason: readDenyReason)
    }
    @MainActor func write(_ value: ConfigValue) throws {
        try valueSchema.validate(value)
        try writer(value)
    }
}
