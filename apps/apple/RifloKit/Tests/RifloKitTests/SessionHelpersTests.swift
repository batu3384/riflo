import Testing
@testable import RifloKit
import RifloCore

@Suite struct SessionHelpersTests {
    @Test func fileNamesCannotEscapeFolder() {
        // yedek dosya adı artık yerelleştirilmiş ("riflo-dosya"/"riflo-file") —
        // beklenti aktif dile göre çözülür, iki dilde de aynı test geçer
        #expect(FileNames.sanitized("../../.ssh/authorized_keys") == "authorized_keys")
        #expect(FileNames.sanitized("..") == L10n.s("riflo-dosya"))
        #expect(FileNames.sanitized(".zshrc") == "zshrc")
        #expect(FileNames.sanitized("C:\\Users\\x\\rapor.pdf") == "rapor.pdf")
        #expect(FileNames.sanitized("  ") == L10n.s("riflo-dosya"))
        #expect(FileNames.sanitized("fotoğraf 1.jpg") == "fotoğraf 1.jpg")
    }

    @Test func mouseMovesCoalesce() {
        let box = MoveMailbox()
        #expect(box.setAbsolute(.mouseMoveAbsolute(x: 1, y: 1)))
        #expect(!box.setAbsolute(.mouseMoveAbsolute(x: 9, y: 9)))
        guard case .mouseMoveAbsolute(let x, _)? = box.take() else { Issue.record("hareket yok"); return }
        #expect(x == 9)
        #expect(box.take() == nil)
    }

    @Test func relativeMovesAccumulate() {
        let box = MoveMailbox()
        #expect(box.addRelative(dx: 3, dy: 1))
        #expect(!box.addRelative(dx: 4, dy: -2))
        guard case .mouseMoveRelative(let dx, let dy)? = box.take() else { Issue.record("hareket yok"); return }
        #expect(dx == 7 && dy == -1)
    }
}
