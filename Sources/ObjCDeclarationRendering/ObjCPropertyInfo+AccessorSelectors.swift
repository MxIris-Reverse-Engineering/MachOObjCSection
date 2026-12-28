import FoundationToolbox
import ObjCDump
import ObjCMetadataSource

extension ObjCPropertyInfo {
    /// The selector the property is read through: its own name unless the
    /// `G` attribute names another.
    package var getterSelector: String {
        customGetter ?? name
    }

    /// The selector the property is written through, whether or not the
    /// property has a setter: `setName:` unless the `S` attribute names
    /// another.
    ///
    /// The trailing colon is not cosmetic: the selector is matched against
    /// `ObjCMethodInfo.name`, which holds the full one, and a setter takes an
    /// argument. `customSetter` carries its own colon.
    package var setterSelector: String {
        customSetter ?? "set\(name.box.uppercasedFirst()):"
    }
}
