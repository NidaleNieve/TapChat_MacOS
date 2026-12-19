// Run with swiftc -O. The companion shell script includes the actual app methods.
import Foundation

func timed<T>(_ job: () -> T) -> T {
    let start = DispatchTime.now().uptimeNanoseconds
    let output = job()
    print(String(format: "%.3f ms", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
    return output
}

@main enum Compare {
    static func main() {
        let sample = String(repeating: "a🌿bcdefghij ",count:2500)
        let user = Message(role:.user,text:String(repeating:"Field notes ",count:150))
        let assistant = Message(role:.assistant,text:String(repeating:"Research ",count:120))
        let history = Array(repeating:[user,assistant],count:2500).flatMap { $0 }
        for _ in 0..<4 {
            print("Find, previous")
            let old = timed {
                let n = CGFloat(max(sample.count, 1))
                return Actual.occurrences(of:"a",in:sample).map { r in
                    min(1,CGFloat(sample.distance(from: sample.startIndex,to:r.lowerBound))/n)
                }
            }
            print("Find, current")
            let new = timed { Actual.matchPositions(of:"a",in:sample) }
            precondition(old == new && new.count == 2500)
            print("Memory transcript, previous")
            let all = timed {
                let part = history.filter { $0.error == nil && !$0.text.isEmpty }
                let text = part.map { m in
                    m.role == .user ? "User: " + String(m.text.prefix(3000)) : "Assistant: " + String(m.text.prefix(800))
                }.joined(separator: "\n\n")
                return text.count > 12000 ? "…" + String(text.suffix(12000)) : text
            }
            print("Memory transcript, current")
            let recent = timed { Actual.transcript(history, from:0) }
            precondition(all == recent)
        }
    }
}
