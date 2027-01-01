import DiskArbitration
import Testing
@testable import Folio

struct USBVolumesTests {
    @Test func explainsDiskArbitrationAndPOSIXBusyErrors() {
        let native = DADissenterCreate(nil, DAReturn(kDAReturnBusy), nil)
        let posix = DADissenterCreate(nil, 49168, nil) // Observed macOS unix_err(EBUSY).
        #expect(USBVolumes.message(for: native).hasPrefix("宗卷正在使用。"))
        #expect(USBVolumes.message(for: posix) == USBVolumes.message(for: native))
    }
}
