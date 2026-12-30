import XCTest
@testable import GalleryCore

/// Finding one photo edited: recolored, cropped, mirrored or turned. The limits come from measurements on public
/// photo collections, which `docs/adr/IOS-0001` lists.
final class EditMatchTests: XCTestCase {
    // MARK: Turning grids

    func testMirroringReadsEveryRowFromTheOtherEnd() {
        let cells = PictureLook.Cells(1 | 1 << 17, 1 << 40, 0, 1 << 63)
        XCTAssertEqual(cells.mirrored, PictureLook.Cells(1 << 15 | 1 << 30, 1 << 39, 0, 1 << 48))
        XCTAssertEqual(cells.mirrored.mirrored, cells)
    }

    func testQuarterTurnsComeBackToTheStart() {
        let cells = PictureLook.Cells(0x0123_4567_89AB_CDEF, 0xFEDC_BA98_7654_3210, 0x0F0F_00FF_F0F0_FF00, 0x8000_0000_0000_0001)
        XCTAssertEqual(cells.turnedLeft.turnedRight, cells)
        XCTAssertEqual(cells.turnedLeft.turnedLeft.turnedLeft.turnedLeft, cells)
        XCTAssertEqual(cells.turnedLeft.turnedLeft, cells.turnedRight.turnedRight)
    }

    /// Turned to the left, the top right corner comes to the top left.
    func testATurnMovesTheCorners() {
        let topRight = PictureLook.Cells(1 << 15, 0, 0, 0)
        XCTAssertEqual(topRight.turnedLeft, PictureLook.Cells(1, 0, 0, 0))
        XCTAssertEqual(topRight.turnedRight, PictureLook.Cells(0, 0, 0, 1 << 63))
    }

    // MARK: Views of the middle

    func testAPictureThatIsntSquareAlsoHasASquareView() throws {
        let wide = try look(of: scene, aspect: 1.5)
        XCTAssertEqual(wide.views.map(\.aspect).map { ($0 * 100).rounded() / 100 }, [1.5, 1.5, 1.5, 1])
        XCTAssertEqual(try look(of: scene, aspect: 1).views.count, 3)
        XCTAssertTrue(PictureLook(brighter: .zero, darker: .zero).views.isEmpty)
    }

    // MARK: Looks that may be an edit

    func testACropOfThePhotoMayBeAnEdit() throws {
        let photo = try look(of: scene, aspect: 1.5)
        for keep in [0.95, 0.85, 0.75] {
            let crop = try look(of: cropped(scene, keep: keep, keepY: keep), aspect: 1.5)
            XCTAssertFalse(photo.isSimilar(to: crop), "today's comparison misses a crop of \(keep)")
            XCTAssertEqual(orientation(photo, crop), .same, "kept \(keep)")
            XCTAssertEqual(orientation(crop, photo), .same, "the other way round")
        }
    }

    func testASquareCropMayBeAnEdit() throws {
        let photo = try look(of: scene, aspect: 1.5)
        let square = try look(of: cropped(scene, keep: 1 / 1.5, keepY: 1), aspect: 1)
        XCTAssertEqual(orientation(photo, square), .same)
    }

    func testAMirroredOrTurnedPhotoMayBeAnEdit() throws {
        let photo = try look(of: scene, aspect: 1.5)
        let mirrored = try look(of: { u, v in scene(1 - u, v) }, aspect: 1.5)
        let left = try look(of: { u, v in scene(1 - v, u) }, aspect: 1 / 1.5)
        let right = try look(of: { u, v in scene(v, 1 - u) }, aspect: 1 / 1.5)
        XCTAssertEqual(orientation(photo, mirrored), .mirrored)
        XCTAssertEqual(orientation(photo, left), .turnedLeft)
        XCTAssertEqual(orientation(photo, right), .turnedRight)
    }

    func testAnotherPhotoIsNoEdit() throws {
        let photo = try look(of: scene, aspect: 1.5)
        let other = try look(of: otherScene, aspect: 1.5)
        XCTAssertNil(orientation(photo, other))
        XCTAssertNil(orientation(photo, try look(of: scene, aspect: 0.75)), "another shape")
    }

    func testPossibleEditsLeaveOutWhatIsSimilarAnywayAndPlainPictures() throws {
        let photo = try look(of: scene, aspect: 1.5)
        let items = [
            (item: CopyCandidate(id: "photo"), look: photo),
            (item: CopyCandidate(id: "crop"), look: try look(of: cropped(scene, keep: 0.8, keepY: 0.8), aspect: 1.5)),
            (item: CopyCandidate(id: "other"), look: try look(of: otherScene, aspect: 1.5)),
            (item: CopyCandidate(id: "again"), look: photo),
            (item: CopyCandidate(id: "plain"), look: try look(of: { _, _ in 0.5 }, aspect: 1.5)),
            (item: CopyCandidate(id: "plain2"), look: try look(of: { _, _ in 0.5 }, aspect: 1.5)),
        ]
        let edits = try XCTUnwrap(CopyGrouping.possibleEdits(items))
        XCTAssertEqual(edits.map { [$0.first, $0.second] }, [[0, 1], [1, 3]])
        XCTAssertNil(CopyGrouping.possibleEdits(items) { true })
    }

    /// A confirmed edit joins the group of the photo, whenever it was taken. Nothing else changes.
    func testAConfirmedEditIsSimilar() throws {
        let items = [
            (item: CopyCandidate(id: "photo", date: 0, pixelCount: 12), look: try look(of: scene, aspect: 1.5)),
            (item: CopyCandidate(id: "crop", date: 86_400, pixelCount: 4), look: try look(of: cropped(scene, keep: 0.8, keepY: 0.8), aspect: 1.5)),
            (item: CopyCandidate(id: "other", date: 10, pixelCount: 12), look: try look(of: otherScene, aspect: 1.5)),
        ]
        XCTAssertEqual(CopyGrouping.similar(items)?.count, 0)
        let edit = PossibleEdit(first: 1, second: 0, orientation: .same)
        XCTAssertEqual(CopyGrouping.similar(items, edits: [edit])?.map { $0.copies.map(\.id) }, [["photo", "crop"]])
    }

    // MARK: Lining up closer looks

    func testACropLinesUpWithThePhoto() throws {
        let photo = try aligned(scene)
        for keep in [0.95, 0.8, 0.65] {
            let crop = try aligned(cropped(scene, keep: keep, keepY: keep))
            XCTAssertTrue(photo.isEdited(into: crop, orientation: .same, aspect: 1.5, otherAspect: 1.5), "kept \(keep)")
            XCTAssertTrue(crop.isEdited(into: photo, orientation: .same, aspect: 1.5, otherAspect: 1.5), "the other way round")
        }
        let offCenter = try aligned { u, v in scene(0.25 + 0.7 * u, 0.05 + 0.7 * v) }
        XCTAssertTrue(photo.isEdited(into: offCenter, orientation: .same, aspect: 1.5, otherAspect: 1.5))
        let square = try aligned(cropped(scene, keep: 1 / 1.5, keepY: 1))
        XCTAssertTrue(photo.isEdited(into: square, orientation: .same, aspect: 1.5, otherAspect: 1))
    }

    func testLightAndColorDontMatter() throws {
        let photo = try aligned(scene)
        let edited = try aligned { u, v in 0.1 + 0.6 * pow(scene(u, v), 1.4) }
        XCTAssertTrue(photo.isEdited(into: edited, orientation: .same, aspect: 1.5, otherAspect: 1.5))
    }

    func testTheTurnFoundInTheLooksIsUndone() throws {
        let photo = try aligned(scene)
        let mirrored = try aligned { u, v in scene(1 - u, v) }
        let left = try aligned { u, v in scene(1 - v, u) }
        XCTAssertTrue(photo.isEdited(into: mirrored, orientation: .mirrored, aspect: 1.5, otherAspect: 1.5))
        XCTAssertTrue(photo.isEdited(into: left, orientation: .turnedLeft, aspect: 1.5, otherAspect: 1 / 1.5))
        XCTAssertFalse(photo.isEdited(into: left, orientation: .turnedRight, aspect: 1.5, otherAspect: 1 / 1.5))
    }

    func testAnotherPhotoDoesntLineUp() throws {
        XCTAssertFalse(try aligned(scene).isEdited(into: try aligned(otherScene), orientation: .same, aspect: 1.5, otherAspect: 1.5))
    }

    /// The moon and the sun: one round shape on a plain ground lines up well, but what is inside it doesn't.
    func testOneShapeOnAPlainGroundNeedsTheSameDetail() throws {
        func disk(_ inside: @escaping (Double, Double) -> Double) -> (Double, Double) -> Double {
            { u, v in hypot(u - 0.5, v - 0.5) < 0.3 ? inside(u, v) : 0.05 }
        }
        let moon = try aligned(disk { u, v in 0.55 + 0.3 * sin(91 * u) * sin(77 * v) })
        let sun = try aligned(disk { _, _ in 0.8 })
        let moonAgain = try aligned(disk { u, v in 0.45 + 0.2 * sin(91 * u) * sin(77 * v) })
        XCTAssertFalse(moon.isEdited(into: sun, orientation: .same, aspect: 1, otherAspect: 1))
        XCTAssertTrue(moon.isEdited(into: moonAgain, orientation: .same, aspect: 1, otherAspect: 1))
    }

    func testOnlyConfirmedEditsRemain() throws {
        let details = [0: try detail(scene), 1: try detail(cropped(scene, keep: 0.8, keepY: 0.8)), 2: try detail(otherScene)]
        let aspects = [0: 1.5, 1: 1.5, 2: 1.5, 3: 1.5]
        let edits = [
            PossibleEdit(first: 0, second: 1, orientation: .same), PossibleEdit(first: 0, second: 2, orientation: .same),
            PossibleEdit(first: 0, second: 3, orientation: .same),
        ]
        XCTAssertEqual(CopyGrouping.confirmedEdits(edits, details: details, aspects: aspects), [edits[0]], "3 has no closer look")
        XCTAssertNil(CopyGrouping.confirmedEdits(edits, details: details, aspects: aspects) { true })
        XCTAssertEqual(CopyGrouping.confirmedEdits([], details: details, aspects: aspects), [])
    }

    // MARK: Helpers

    private func orientation(_ first: PictureLook, _ second: PictureLook) -> Orientation? {
        EditLooks([first, second]).orientation(of: 1, from: 0)
    }

    /// Shapes and fine stripes in shares of the width and height, as brightness from 0 to 1.
    private let scene: (Double, Double) -> Double = { u, v in
        var light = 0.45 + 0.08 * sin(53 * u + 11 * v) * sin(41 * v)
        if (0.15..<0.4).contains(u), (0.2..<0.7).contains(v) { light += 0.35 }
        if (0.55..<0.85).contains(u), (0.1..<0.45).contains(v) { light -= 0.3 }
        if hypot(u - 0.7, v - 0.75) < 0.12 { light += 0.25 }
        return light
    }

    private let otherScene: (Double, Double) -> Double = { u, v in
        var light = 0.5 + 0.08 * sin(29 * u) * sin(67 * v + 5 * u)
        if (0.5..<0.9).contains(u), (0.5..<0.9).contains(v) { light += 0.3 }
        if hypot(u - 0.25, v - 0.3) < 0.15 { light -= 0.3 }
        return light
    }

    private func cropped(_ picture: @escaping (Double, Double) -> Double, keep: Double, keepY: Double) -> (Double, Double) -> Double {
        { u, v in picture((1 - keep) / 2 + keep * u, (1 - keepY) / 2 + keepY * v) }
    }

    private func rgba(width: Int, height: Int, _ picture: (Double, Double) -> Double) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt8(max(0, min(255, (picture((Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height)) * 255).rounded())))
                bytes += [value, value, value, 255]
            }
        }
        return bytes
    }

    private func look(of picture: (Double, Double) -> Double, aspect: Double) throws -> PictureLook {
        try XCTUnwrap(PictureLook(rgba: rgba(width: PictureLook.sampleWidth, height: PictureLook.sampleHeight, picture), aspect: aspect))
    }

    private func detail(_ picture: (Double, Double) -> Double) throws -> PictureDetail {
        try XCTUnwrap(PictureDetail(drawing: rgba(width: PictureDetail.sampleSide, height: PictureDetail.sampleSide, picture)))
    }

    private func aligned(_ picture: (Double, Double) -> Double) throws -> AlignedPicture {
        AlignedPicture(try detail(picture))
    }
}
