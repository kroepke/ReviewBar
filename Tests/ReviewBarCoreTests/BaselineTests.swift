import Foundation
import Testing
@testable import ReviewBarCore

private func baseline(hash: String = "h", size: Int = 100, ask: Date? = nil) -> ChangeBaseline {
    ChangeBaseline(bodyHash: hash, size: size, latestAsk: ask)
}

@Suite struct BaselineTests {
    @Test func smallSizeChangeIsNotSubstantial() {
        #expect(!isSubstantialChange(from: baseline(size: 100), to: baseline(size: 149)))
    }

    @Test func sizeChangeOverFloorIsSubstantial() {
        #expect(isSubstantialChange(from: baseline(size: 100), to: baseline(size: 151)))
    }

    @Test func twentyPercentThresholdForLargeBaselines() {
        #expect(!isSubstantialChange(from: baseline(size: 1000), to: baseline(size: 1199)))
        #expect(isSubstantialChange(from: baseline(size: 1000), to: baseline(size: 1201)))
        #expect(isSubstantialChange(from: baseline(size: 1000), to: baseline(size: 799)))
    }

    @Test func bodyHashChangeIsSubstantial() {
        #expect(isSubstantialChange(from: baseline(hash: "a"), to: baseline(hash: "b")))
    }

    @Test func laterAskIsSubstantial() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        #expect(isSubstantialChange(from: baseline(ask: t), to: baseline(ask: t.addingTimeInterval(1))))
        #expect(isSubstantialChange(from: baseline(ask: nil), to: baseline(ask: t)))
        #expect(!isSubstantialChange(from: baseline(ask: t), to: baseline(ask: t)))
        #expect(!isSubstantialChange(from: baseline(ask: t), to: baseline(ask: nil)))
    }

    @Test func hashIsSHA256Hex() {
        let item = makeItem(body: "abc")
        let b = ChangeBaseline(item: item, latestAsk: nil)
        #expect(b.bodyHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
