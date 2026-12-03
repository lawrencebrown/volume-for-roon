import Foundation

func formattedRoonVolume(
    _ value: Double,
    type: String?,
    minimum: Double?,
    maximum: Double?
) -> String {
    let number = value.rounded() == value
        ? String(Int(value))
        : String(format: "%.1f", value)
    if type == "db" { return "\(number) dB" }
    if type == "number", minimum == 0, maximum == 100 { return "\(number)%" }
    return number
}
