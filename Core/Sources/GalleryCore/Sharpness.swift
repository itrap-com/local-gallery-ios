/// How sharp a photo is, to suggest keeping the sharpest of several tries at one shot.
///
/// It is the share of fine edges in all edges of a grey version 512 pixels long: how strongly brightness bends
/// (the Laplacian) against how strongly it changes (the gradient). Light, contrast and compression hardly
/// change it, blur lowers it. On Copydays photos a slight blur lowered it by 0.26 of a doubling (median), a
/// strong blur by 0.78, camera shake by 0.49, while darker, flatter, harder or heavily compressed versions
/// stayed within 0.04.
public enum Sharpness {
    /// How long the grey version is.
    public static let side = 512
    /// How much sharper, as a share, one photo has to be to count as sharper: 2^0.2, about 15 %.
    static let clearMargin = 1.1487

    /// The sharpness of a grey picture of `width` x `height` bytes, from the top row down. Nil when it is too
    /// small or has no edges at all.
    public static func measure(gray: [UInt8], width: Int, height: Int) -> Double? {
        guard width >= 16, height >= 16, gray.count == width * height else { return nil }
        var bends = 0.0
        var changes = 0.0
        // Borders are left out: some versions have a frame of their own.
        for y in 4..<(height - 4) {
            let row = y * width
            for x in 4..<(width - 4) {
                let i = row + x
                let center = Int(gray[i])
                let (left, right) = (Int(gray[i - 1]), Int(gray[i + 1]))
                let (up, down) = (Int(gray[i - width]), Int(gray[i + width]))
                bends += Double(abs(4 * center - left - right - up - down))
                changes += Double(abs(right - left) + abs(down - up))
            }
        }
        guard changes > 0 else { return nil }
        return bends / changes
    }

    /// Whether `a` is clearly sharper than `b`.
    static func isClearlySharper(_ a: Double, than b: Double) -> Bool {
        a >= b * clearMargin
    }
}

extension CopyGrouping {
    /// Marks the photo that is clearly sharper than every other in its group, and those clearly less sharp
    /// than the sharpest. When the sharpest ties with the suggested photo on what matters more, being a
    /// favorite and the number of pixels, it is suggested instead, but only when it is similar to every
    /// other photo of the group too, so the one that stays still looks like each of the rest.
    ///
    /// `sharpness` holds what is known by identifier, `looks` the photos' looks. A group with any photo whose
    /// sharpness isn't known is left as it is: a guess about one could suggest the wrong photo.
    public static func preferringSharpest(
        _ groups: [CopyGroup], sharpness: [String: Double], looks: [String: PictureLook]
    ) -> [CopyGroup] {
        groups.map { group in
            guard let kept = group.kept, !kept.isVideo else { return group }
            let known = group.copies.compactMap { copy in sharpness[copy.id].map { (copy, $0) } }
            guard known.count == group.copies.count, let (best, top) = known.max(by: { $0.1 < $1.1 }) else { return group }
            var result = group
            result.lessSharpIDs = Set(known.filter { $0.0.id != best.id && Sharpness.isClearlySharper(top, than: $0.1) }.map(\.0.id))
            guard result.lessSharpIDs.count == group.copies.count - 1 else { return result }
            result.sharpestID = best.id
            let ties = best.worth.contains(.favorite) == kept.worth.contains(.favorite) && best.pixelCount == kept.pixelCount
            guard best.id != kept.id, ties, let look = looks[best.id] else { return result }
            let matcher = LookMatcher(look)
            let alike = group.copies.allSatisfy { copy in
                guard copy.id != best.id else { return true }
                if group.edits[copy.id] != nil || group.edits[best.id] != nil { return false }
                guard let other = looks[copy.id] else { return false }
                let isNear = abs((copy.date ?? -.infinity) - (best.date ?? .infinity)) <= PictureLook.nearInTime
                return matcher.isSimilar(other, isNearInTime: isNear)
            }
            guard alike else { return result }
            result.copies = [best] + group.copies.filter { $0.id != best.id }
            result.keptID = best.id
            return result
        }
    }
}
