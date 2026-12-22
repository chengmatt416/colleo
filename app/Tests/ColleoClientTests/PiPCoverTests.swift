@testable import ColleoClient
import CoreGraphics
import Testing

struct PiPCoverTests {
    /// The picture is as high as the layer and stands in its middle: the cover does too.
    @Test func aPasswordFieldIsCoveredWhereThePictureShowsIt() {
        let field = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.1)
        let r = PiPFeed.places([field], window: CGSize(width: 400, height: 400), in: CGSize(width: 300, height: 100))[0]
        #expect(r == CGRect(x: 124, y: 79, width: 52, height: 12))
    }
    @Test func withoutTheWindowsSizeEverythingIsCovered() {
        #expect(PiPFeed.places([.zero], window: nil, in: CGSize(width: 30, height: 10)) == [CGRect(x: 0, y: 0, width: 30, height: 10)])
    }
}
