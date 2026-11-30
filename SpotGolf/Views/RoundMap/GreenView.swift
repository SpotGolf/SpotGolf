import CourseDataSwift
import CoreLocation
import SwiftUI

/// The shown hole's green, drawn by the app so it can zoom in past the map's limit, for putts:
/// the green with its slope heat map, the bunkers and water near it, the GPS track, the spots, the pin and the player,
/// with feet between the strokes. The spots are added, moved and opened here, and the pin can be
/// dragged. Unlike the map, a tap does not drop a target.
/// See plans/2026-10-17-green-view.md.
struct GreenView: View {
    let round: Round
    let shownHoleIndex: Int
    let trackLine: [CLLocationCoordinate2D]
    /// The fixes where the hole could start, for the time of a spot placed by hand.
    let startWindow: [TrackPoint]
    let suggestions: [StrokeSuggestion]
    @Binding var spot: SpotSelection
    /// The X in the top bar.
    let close: () -> Void

    @Environment(PhoneServices.self) private var services
    @State private var projection: GreenProjection?
    /// Bunkers and water near the green.
    @State private var hazards: [Feature] = []
    /// The green's slopes and their picture, made once. Nil for a green without elevation data.
    @State private var heatMap: GreenHeatMap?
    @State private var heatMapImage: CGImage?
    /// The flame button's choice, kept from green to green.
    @AppStorage(SettingsKey.showsGreenHeatMap) private var showsHeatMap = true
    /// The pinch's last magnification and the pan's last translation, to apply each change once.
    @State private var lastMagnification: CGFloat = 1
    @State private var lastPan: CGSize = .zero
    /// The spot a long press holds, and where it is dragged, until the finger lifts.
    @State private var draggingStroke: Stroke?
    @State private var strokeDrag: SpotDrag?
    /// How far the dragged pin is from where it stands. Nil when it is not being dragged.
    @State private var pinOffset: CGSize?
    /// The spot a long press is adding, until the finger lifts.
    @State private var newSpot: SpotDrag?

    /// A dragged spot or pin lands this far above the finger, where a thumb does not hide it.
    private static let dropLift: CGFloat = 70
    /// Hazards with a corner this close to the green's center are drawn, in meters.
    private static let hazardReach: CLLocationDistance = 80
    private static let fringe = Color(red: 0.22, green: 0.42, blue: 0.18)
    private static let greenFill = Color(red: 0.42, green: 0.70, blue: 0.32)
    private static let sand = Color(red: 0.93, green: 0.86, blue: 0.66)
    private static let water = Color(red: 0.25, green: 0.50, blue: 0.80)

    private var location: CLLocation? {
        round.isActive ? services.locationManager.lastLocation : nil
    }

    private var strokes: [Stroke] {
        round.hole(at: shownHoleIndex).strokes
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ground
                .overlay(alignment: .topTrailing) {
                    pinDistance
                }
                .overlay(alignment: .bottomLeading) {
                    heatMapButton
                }
        }
        .onAppear {
            loadHazards()
            loadHeatMap()
        }
    }

    // MARK: - Top bar

    /// The title in the middle and the X on the right.
    private var topBar: some View {
        Text("Green View")
            .font(.headline)
            .accessibilityIdentifier("GreenViewTitle")
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .frame(width: 36, height: 36)
                        .background(.regularMaterial)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Green View")
                .accessibilityIdentifier("CloseGreenView")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.thickMaterial)
    }

    /// The feet to the pin in the box where the map shows the yards to it, during a round only.
    @ViewBuilder
    private var pinDistance: some View {
        if let feet = feetToPin {
            InformationBox(value: "\(feet)",
                           caption: round.hasKnownPin(holeIndex: shownHoleIndex) ? "ft to pin" : "ft to center",
                           identifier: "GreenViewPinDistance")
                .padding(.trailing, 12)
                .padding(.top, 12)
        }
    }

    /// The flame at the bottom left, where the map has its dot menu: hides and shows the heat map.
    /// Not on a green without elevation data, which has no heat map.
    @ViewBuilder
    private var heatMapButton: some View {
        if heatMapImage != nil {
            Button {
                showsHeatMap.toggle()
            } label: {
                Image(systemName: showsHeatMap ? "flame.fill" : "flame")
                    .font(.title3)
                    .foregroundStyle(.blue)
                    .frame(width: 44, height: 44)
                    .background(.thickMaterial)
                    .clipShape(Circle())
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            }
            .accessibilityLabel(showsHeatMap ? "Hide heat map" : "Show heat map")
            .accessibilityIdentifier("GreenViewHeatMap")
            // Where the map's button bar puts the dot menu
            .padding(.leading, 16)
            .padding(.bottom, 32)
        }
    }

    /// Feet from the player to the pin, or to the green's center without one. Nil outside a round.
    private var feetToPin: Int? {
        guard let location, let pin = round.targetCoordinate(holeIndex: shownHoleIndex) else { return nil }
        return Self.feet(location.coordinate, pin)
    }

    private static func feet(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Int {
        Int((CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) * MapGeometry.feetPerMeter).rounded())
    }

    // MARK: - Ground

    private var ground: some View {
        ZStack {
            Canvas { context, _ in
                guard let projection else { return }
                drawGround(in: &context, projection)
            }
            .gesture(zoomTapGesture)
            .gesture(addSpotGesture)

            if let projection {
                markers(projection)
            }
        }
        .background(Self.fringe)
        .clipped()
        // Contains its markers, so they keep their own identifiers
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("GreenViewGround")
        .contentShape(Rectangle())
        .coordinateSpace(.named(Self.space))
        .simultaneousGesture(panGesture)
        .simultaneousGesture(pinchGesture)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if projection == nil, let green = round.green(holeIndex: shownHoleIndex) {
                projection = GreenProjection(green: green.polygon,
                                             heading: MapGeometry.heading(of: round, holeIndex: shownHoleIndex) ?? 0,
                                             size: size)
            } else {
                projection?.resize(to: size)
            }
        }
    }

    private static let space = "GreenViewSpace"

    private func loadHazards() {
        guard let center = round.greenCenter(holeIndex: shownHoleIndex) else { return }
        let middle = CLLocation(latitude: center.latitude, longitude: center.longitude)
        hazards = round.course.features.filter { feature in
            (feature.type == .bunker || feature.type == .water)
                && feature.polygon.contains { middle.distance(from: $0.clLocation) < Self.hazardReach }
        }
    }

    private func loadHeatMap() {
        guard let green = round.green(holeIndex: shownHoleIndex), let surface = green.surface else { return }
        let heatMap = GreenHeatMap(surface: surface, polygon: green.polygon)
        self.heatMap = heatMap
        heatMapImage = heatMap.makeImage()
    }

    /// The hazards, the green, the track, and the lines between strokes.
    private func drawGround(in context: inout GraphicsContext, _ projection: GreenProjection) {
        func path(_ coordinates: [CLLocationCoordinate2D], closed: Bool) -> Path {
            var path = Path()
            path.addLines(coordinates.map(projection.point(for:)))
            if closed { path.closeSubpath() }
            return path
        }

        for hazard in hazards {
            context.fill(path(hazard.polygon.map(\.clCoordinate), closed: true),
                         with: .color(hazard.type == .water ? Self.water : Self.sand))
        }
        if let green = round.green(holeIndex: shownHoleIndex) {
            let outline = path(green.polygon.map(\.clCoordinate), closed: true)
            context.fill(outline, with: .color(Self.greenFill))
            if showsHeatMap, let heatMap, let heatMapImage {
                drawHeatMap(heatMap, image: heatMapImage, clippedTo: outline, in: &context, projection)
            }
            context.stroke(outline, with: .color(.white.opacity(0.8)), lineWidth: 1)
        }
        if trackLine.count >= 2 {
            context.stroke(path(trackLine, closed: false), with: .color(.blue),
                           style: StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [6, 4]))
        }
        for line in strokeLines {
            context.stroke(path(line.coordinates, closed: false), with: .color(.white), lineWidth: 1)
        }
    }

    /// The slope colors as a smooth picture, cut to the green's outline, with downhill arrows.
    private func drawHeatMap(_ heatMap: GreenHeatMap, image: CGImage, clippedTo outline: Path,
                             in context: inout GraphicsContext, _ projection: GreenProjection) {
        func point(column: Double, row: Double) -> CGPoint {
            projection.point(for: heatMap.coordinate(column: column, row: row).clCoordinate)
        }

        // The picture covers every cell, from the outer edge of the first to that of the last.
        // Its corners place it, so it turns with the hole's direction of play.
        let topLeft = point(column: -0.5, row: Double(heatMap.rows) - 0.5)
        let topRight = point(column: Double(heatMap.columns) - 0.5, row: Double(heatMap.rows) - 0.5)
        let bottomLeft = point(column: -0.5, row: -0.5)
        var picture = context
        picture.clip(to: outline)
        picture.concatenate(CGAffineTransform(a: topRight.x - topLeft.x, b: topRight.y - topLeft.y,
                                              c: bottomLeft.x - topLeft.x, d: bottomLeft.y - topLeft.y,
                                              tx: topLeft.x, ty: topLeft.y))
        picture.draw(Image(decorative: image, scale: 1).interpolation(.high), in: CGRect(x: 0, y: 0, width: 1, height: 1))

        // An arrow on every second cell, and on every cell once they are far enough apart
        let cellPoints = projection.pointsPerMeter * heatMap.spacing
        let step = cellPoints >= Self.arrowSpread ? 1 : 2
        let unit = min(cellPoints, Self.arrowSpread)
        let radians = projection.heading * .pi / 180
        var arrows = Path()
        for cell in heatMap.cells
        where cell.isOnGreen && cell.column % step == 0 && cell.row % step == 0 && cell.slopePercent >= 0.5 {
            let center = point(column: Double(cell.column), row: Double(cell.row))
            // 0.5 cells long at 1%, up to 1.6 cells at 4% and more
            let length = unit * min(1.6, 0.4 * cell.slopePercent + 0.1)
            // Turned as the ground is. Up on the screen is negative y.
            let dx = cell.downhillEast * cos(radians) - cell.downhillNorth * sin(radians)
            let dy = -(cell.downhillEast * sin(radians) + cell.downhillNorth * cos(radians))
            let tail = CGPoint(x: center.x - dx * length / 2, y: center.y - dy * length / 2)
            let tip = CGPoint(x: center.x + dx * length / 2, y: center.y + dy * length / 2)
            let head = min(length * 0.45, unit * 0.45)
            arrows.move(to: tail)
            arrows.addLine(to: tip)
            for turn in [2.6, -2.6] {
                let angle = atan2(dy, dx) + turn
                arrows.move(to: tip)
                arrows.addLine(to: CGPoint(x: tip.x + cos(angle) * head, y: tip.y + sin(angle) * head))
            }
        }
        context.stroke(arrows, with: .color(.black.opacity(0.75)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
    }

    /// Cells this many points apart each get an arrow, and arrows grow no further.
    private static let arrowSpread: Double = 28

    private var strokeLines: [StrokeLine] {
        MapGeometry.strokeLines(strokes)
    }

    // MARK: - Markers

    @ViewBuilder
    private func markers(_ projection: GreenProjection) -> some View {
        ZStack {
            distanceLabels(projection)
            ForEach(MapGeometry.stacked(suggestions)) { suggestion in
                if let coordinate = suggestion.coordinate {
                    SuggestionPin(kind: suggestion.kind) {
                        SpotActions.takeSuggestion(suggestion, round: round, holeIndex: shownHoleIndex,
                                                   services: services, spot: &spot)
                    }
                    .standingSuggestion(at: projection.point(for: coordinate))
                }
            }
            ForEach(Array(strokes.enumerated()), id: \.element.id) { index, stroke in
                spotMarker(index: index, stroke: stroke, projection: projection)
            }
            if let pin = round.pin(onHole: shownHoleIndex) {
                pinMarker(pin, projection: projection)
            }
            if let location {
                PlayerDot()
                    .position(projection.point(for: location.coordinate))
                    .allowsHitTesting(false)
            }
            if let newSpot {
                // Last, so it is drawn over everything while it is placed
                SpotPin(number: strokes.count + 1, stroke: Stroke(coordinate: projection.coordinate(at: newSpot.dot)),
                        isDragging: true) {}
                    .standing(at: newSpot.dot)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Feet on the middle of each line between strokes, always shown.
    private func distanceLabels(_ projection: GreenProjection) -> some View {
        ZStack {
            ForEach(strokeLines.indices, id: \.self) { index in
                DistanceLabel(value: strokeLines[index].feet, unit: .feet, identifier: "GreenStrokeDistance_\(index + 1)")
                    .fixedSize()
                    .position(projection.point(for: strokeLines[index].midpoint))
            }
        }
        .allowsHitTesting(false)
    }

    private func spotMarker(index: Int, stroke: Stroke, projection: GreenProjection) -> some View {
        let isDragging = draggingStroke?.id == stroke.id
        let dot = projection.point(for: stroke.coordinate)
        return SpotPin(number: index + 1, stroke: stroke, isDragging: isDragging) {
            spot.newIndex = index
            spot.stroke = stroke
        }
        .offset(isDragging ? strokeDrag.map { CGSize(width: $0.dot.x - dot.x, height: $0.dot.y - dot.y) } ?? .zero : .zero)
        .gesture(
            SpotPressGesture(minimumDuration: 0.3, space: .named(Self.space), lift: Self.dropLift, dot: { dot }) { drag in
                draggingStroke = stroke
                strokeDrag = drag
            } ended: { drag in
                // A spot the finger did not move stays where it is
                if let drag, drag.follows {
                    SpotActions.move(stroke, to: projection.coordinate(at: drag.dot), round: round,
                                     startWindow: startWindow, services: services)
                }
                draggingStroke = nil
                strokeDrag = nil
            }
        )
        .standing(at: dot)
    }

    /// The flag, which can be dragged to move the pin. A drop off the green springs back.
    private func pinMarker(_ pin: PinLocation, projection: GreenProjection) -> some View {
        let base = projection.point(for: pin.coordinate)
        let offset = pinOffset ?? .zero
        return PinFlag(source: pin.source, scale: MapGeometry.flagScale(metersPerPoint: 1 / projection.pointsPerMeter),
                       raised: MapGeometry.hasPinsOnGreen(round, holeIndex: shownHoleIndex,
                                                          suggestions: suggestions))
            .overlay(alignment: .bottomLeading) {
                if pinOffset != nil {
                    // While dragged, a bullseye on the pole's base shows where the pin would land,
                    // as on a dragged spot
                    TargetMarker()
                        .frame(width: 0, height: 0)
                        .offset(x: PinFlag.poleWidth / 2)
                        .allowsHitTesting(false)
                }
            }
            // A larger area to grab than the thin pole
            .padding(Self.pinGrab)
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.3)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
                    .onChanged { value in
                        guard case .second(true, let drag) = value else { return }
                        if pinOffset == nil {
                            withAnimation(.easeOut(duration: 0.15)) {
                                pinOffset = CGSize(width: 0, height: -Self.dropLift)
                            }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                        if let drag {
                            pinOffset = CGSize(width: drag.location.x - base.x, height: drag.location.y - Self.dropLift - base.y)
                        }
                    }
                    .onEnded { value in
                        guard case .second(true, _) = value, let pinOffset else {
                            pinOffset = nil
                            return
                        }
                        let drop = projection.coordinate(at: CGPoint(x: base.x + pinOffset.width, y: base.y + pinOffset.height))
                        if round.isOnGreen(drop, holeIndex: shownHoleIndex) {
                            services.roundStore.setPin(drop, holeIndex: shownHoleIndex, roundID: round.id)
                            self.pinOffset = nil
                        } else {
                            UINotificationFeedbackGenerator().notificationOccurred(.warning)
                            withAnimation(.spring(duration: 0.3)) {
                                self.pinOffset = nil
                            }
                        }
                    }
            )
            .accessibilityIdentifier("GreenViewPin")
            // The pole's base, inside the grab padding, on the pin
            .frame(width: 0, height: 0, alignment: .bottomLeading)
            .offset(x: offset.width - Self.pinGrab - PinFlag.poleWidth / 2, y: offset.height + Self.pinGrab)
            .position(base)
    }

    private static let pinGrab: CGFloat = 14

    // MARK: - Gestures

    /// Pans the ground, unless a spot or the pin is being dragged.
    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard draggingStroke == nil, pinOffset == nil, newSpot == nil else {
                    lastPan = value.translation
                    return
                }
                projection?.pan(by: CGSize(width: value.translation.width - lastPan.width,
                                           height: value.translation.height - lastPan.height))
                lastPan = value.translation
            }
            .onEnded { _ in lastPan = .zero }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                projection?.zoom(by: value.magnification / lastMagnification, at: value.startLocation)
                lastMagnification = value.magnification
            }
            .onEnded { _ in lastMagnification = 1 }
    }

    /// A double tap zooms in 2x there.
    private var zoomTapGesture: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in projection?.zoom(by: 2, at: value.location) }
    }

    /// A long press adds a spot there, which can be dragged into place before the finger lifts.
    private var addSpotGesture: some UIGestureRecognizerRepresentable {
        SpotPressGesture(minimumDuration: 0.5, space: .named(Self.space), lift: Self.dropLift) { newSpot = $0 } ended: { drag in
            if let drag, let projection {
                SpotActions.addSpot(at: projection.coordinate(at: drag.dot), round: round, holeIndex: shownHoleIndex,
                                    startWindow: startWindow, services: services, spot: &spot)
            }
            newSpot = nil
        }
    }
}

/// The player on the green: a blue dot with a white ring, as on the map.
private struct PlayerDot: View {
    var body: some View {
        Circle()
            .fill(.blue)
            .frame(width: 16, height: 16)
            .overlay { Circle().stroke(.white, lineWidth: 3) }
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .accessibilityLabel("Your location")
    }
}
