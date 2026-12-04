import Foundation
import CtrlLookupDictionary

let args = Array(CommandLine.arguments.dropFirst())
if args.count < 3 {
    fputs("Usage: CtrlLookupDictionarySetup <english|chinese> <source-file> <--install|--replace>\n", stderr)
    exit(2)
}

let direction = args[0].lowercased()
let sourcePath = args[1]
let mode = args[2]
let overwrite: Bool
switch mode {
case "--install": overwrite = false
case "--replace": overwrite = true
default:
    fputs("Unknown mode '\(mode)'. Expected --install or --replace.\n", stderr)
    exit(2)
}

do {
    let count: Int
    switch direction {
    case "english":
        count = try DictionaryBuilder.build(csvPath: sourcePath, destination: OfflineDictionary.defaultPath, overwrite: overwrite)
        print("Installed English dictionary (\(count) entries) to \(OfflineDictionary.defaultPath)")
    case "chinese":
        count = try ChineseDictionaryBuilder.build(gzipPath: sourcePath, destination: OfflineDictionary.chinesePath, overwrite: overwrite)
        print("Installed Chinese dictionary (\(count) entries) to \(OfflineDictionary.chinesePath)")
    default:
        fputs("Unknown direction '\(direction)'. Expected english or chinese.\n", stderr)
        exit(2)
    }
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
