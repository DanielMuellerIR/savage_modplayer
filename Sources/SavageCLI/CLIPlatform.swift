import Foundation
import SavageModPlayerCore
#if os(Windows)
import WinSDK
#endif

func cliURL(_ path: String, isDirectory: Bool = false) -> URL {
    #if os(Windows)
    WindowsFileOperations.url(filePath: path, isDirectory: isDirectory)
    #else
    URL(fileURLWithPath: path, isDirectory: isDirectory)
    #endif
}

func cliPath(_ url: URL) -> String {
    #if os(Windows)
    (try? WindowsFileOperations.fileSystemPath(url)) ?? url.path
    #else
    url.path
    #endif
}

func writeCLIText(_ text: String, to output: FileHandle) {
    #if os(Windows)
    var mode: DWORD = 0
    if GetConsoleMode(output._handle, &mode) {
        // Unicode direkt an die native Konsole senden, unabhängig von deren Codepage.
        let characters = Array(text.utf16)
        characters.withUnsafeBufferPointer { buffer in
            var written: DWORD = 0
            _ = WriteConsoleW(output._handle, buffer.baseAddress, DWORD(buffer.count), &written, nil)
        }
    } else {
        // Umleitungen und Pipes liefern UTF-8 für Skripte und andere Programme.
        try? output.write(contentsOf: Data(text.utf8))
    }
    #else
    output.write(Data(text.utf8))
    #endif
}

#if os(Windows)
/// Textzeilen wie Swift.print ausgeben, auch bei einer Konsole ohne UTF-8-Codepage.
func print(_ text: String) {
    writeCLIText(text + "\n", to: .standardOutput)
}
#endif
