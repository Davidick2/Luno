import SwiftUI

struct SeekBar: View {
    let time: Double
    let duration: Double
    @Binding var preview: Double?
    var commit: (Double) -> Void
    @GestureState private var tracking = false
    static func target(_ x: CGFloat, width: CGFloat, duration: Double) -> Double {
        guard x.isFinite, width.isFinite, duration.isFinite, duration > 0, width > 0 else { return 0 }
        return max(0,min(1,Double(x/width))) * duration
    }
    var body: some View {
        GeometryReader { geo in
            let progress = min(1,max(0,(preview ?? time) / max(duration,0.001)))
            let width = geo.size.width
            let dot: CGFloat = tracking ? 19 : 12
            ZStack(alignment:.leading) {
                Capsule().fill(.primary.opacity(0.23))
                Capsule().fill(.primary).frame(width:width * progress)
                Circle().fill(.primary).frame(width:dot,height:dot)
                    .offset(x:(width-dot) * progress)
            }.frame(height:tracking ? 8 : 5)
            .frame(width:width,height:44,alignment:.leading).contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                .updating($tracking) { _,state,_ in state = true }
                .onChanged { preview = Self.target($0.location.x,width:width,duration:duration) }
                .onEnded { value in
                    let target = Self.target(value.location.x,width:width,duration:duration)
                    preview = nil
                    commit(target)
                })
            .onChange(of:tracking) { _,moving in if !moving { preview = nil } }
        }.frame(height:44).accessibilityElement(children:.ignore)
        .accessibilityLabel("Позиція відтворення")
        .accessibilityValue((preview ?? time).clock + " з " + duration.clock)
        .accessibilityHint("Зміна на 10 секунд")
        .disabled(!duration.isFinite || duration <= 0)
        .accessibilityAdjustableAction { direction in
            commit(max(0,min(duration,time + (direction == .increment ? 10 : -10))))
        }
    }
}
