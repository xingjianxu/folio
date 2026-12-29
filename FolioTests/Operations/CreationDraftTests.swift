import Testing
@testable import Folio

struct CreationDraftTests {
    @Test func extensionKeepsInvalidSegmentsAndDoesNotDuplicateAnExistingSuffix() throws {
        var draft = CreationDraft(name: "A\r\nB.tar.gz\nC/D\n.\n..\nE/\n../F\nG//H\n", isBatch: true,
                                  fileExtension: ".tar.gz")
        #expect(try draft.paths() == [
            "A.tar.gz", "B.tar.gz", "C/D.tar.gz", ".", "..", "E/", "../F.tar.gz", "G//H.tar.gz"
        ])
        for suffix in [".", "../escape", "a/b", "tar..gz", "foo\nbar", "ab\0"] {
            draft.fileExtension = suffix
            #expect(throws: ActionFailure.self) { try draft.paths() }
        }
    }
}
