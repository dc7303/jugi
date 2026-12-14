import AppKit
import JugiMenuCore
import Testing

@Test(arguments: Symbol.allCases)
func everySymbolTheAppDrawsExists(_ symbol: Symbol) {
    #expect(NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil) != nil, "\(symbol.rawValue)")
}
