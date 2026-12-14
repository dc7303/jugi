import AppKit

extension IconLook {
    /// The look in the menu bar: an 18 by 18 point template image, which macOS tints to suit the menu bar. AppKit draws
    /// its PDF at the scale of the screen, so it is as sharp at 1x as at 2x.
    public var image: NSImage {
        let image = NSImage(data: pdf)!
        image.isTemplate = true
        return image
    }
}
