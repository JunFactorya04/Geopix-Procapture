import SwiftUI
import AVFoundation

struct GradientHandles: View {
    let layer: GPGradient
    let size: CGSize
    let move: (Int,CGPoint,CGSize) -> Void
    let done: () -> Void
    @State private var start: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let fit = AVMakeRect(aspectRatio:size, insideRect:CGRect(origin:.zero,size:geo.size))
            let pts = layer.handles(fit.size)
            ZStack(alignment:.topLeading) {
                Canvas { ctx, dim in
                    let reach = 2*hypot(dim.width,dim.height)
                    let theta = layer.angle * Double.pi/180
                    let dx = sin(theta)*reach, dy = -cos(theta)*reach
                    var path = Path()
                    if layer.shape == .linear {
                        for p in pts {
                            path.move(to:CGPoint(x:p.x-dx,y:p.y-dy))
                            path.addLine(to:CGPoint(x:p.x+dx,y:p.y+dy))
                        }
                        path.move(to:pts[1])
                        path.addLine(to:pts[2])
                    } else {
                        for fraction in [1.0,1-layer.feather] {
                            let r = min(dim.width,dim.height)*layer.radius*fraction
                            path.addEllipse(in:CGRect(x:pts[0].x-r,y:pts[0].y-r,width:r*2,height:r*2))
                        }
                    }
                    ctx.stroke(path,with:.color(.black.opacity(0.55)),lineWidth:2)
                    ctx.stroke(path,with:.color(.white),lineWidth:1)
                }.allowsHitTesting(false)
                ForEach([1,2,0],id:\.self) { i in
                    Circle().fill(i == 0 ? Color.orange : .white)
                        .overlay(Circle().stroke(.black,lineWidth:1))
                        .frame(width:15,height:15)
                        .frame(width:36,height:36).contentShape(Circle())
                        .gesture(DragGesture(minimumDistance:1,coordinateSpace:.named("gpMask"))
                            .onChanged { g in
                                let origin = start ?? pts[i]
                                start = origin
                                move(i,CGPoint(x:origin.x+g.translation.width,y:origin.y+g.translation.height),fit.size)
                            }.onEnded { _ in start = nil; done() })
                        .accessibilityLabel(i == 0 ? "Move mask" : "Rotate and resize mask")
                        .position(pts[i])
                }
            }
            .frame(width:fit.width,height:fit.height)
            .coordinateSpace(name:"gpMask").clipped()
            .position(x:fit.midX,y:fit.midY)
        }
    }
}
