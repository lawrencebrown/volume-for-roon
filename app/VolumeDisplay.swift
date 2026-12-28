import Foundation

func formattedRoonVolume(_ value: Double, type: String?) -> String {
    let number = value.rounded() == value
        ? String(Int(value))
        : String(format: "%.1f", value)
    return type == "db" ? "\(number) dB" : number
}
