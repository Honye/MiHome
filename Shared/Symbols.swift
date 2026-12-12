/// 设备类别对应的系统图标。
func symbolName(category: String, isOn: Bool = false) -> String {
    switch category {
    case "light": isOn ? "lightbulb.fill" : "lightbulb"
    case "switch": isOn ? "lightswitch.on.fill" : "lightswitch.off"
    case "outlet": "poweroutlet.type.i"
    case "air-conditioner": "air.conditioner.horizontal"
    case "fan": "fan"
    case "curtain": "curtains.closed"
    case "airer": "hanger"
    case "vacuum": "robotic.vacuum"
    case "occupancy-sensor", "motion-sensor": "sensor"
    case "temperature-humidity-sensor": "thermometer.medium"
    case "magnet-sensor": "door.left.hand.closed"
    case "air-purifier": "air.purifier"
    case "humidifier": "humidifier"
    case "dehumidifier": "dehumidifier"
    case "heater": "heater.vertical"
    case "speaker": "hifispeaker"
    case "router", "gateway": "wifi.router"
    case "control-panel": "rectangle.on.rectangle"
    case "camera": "web.camera"
    default: "powerplug"
    }
}

/// 环境读数对应的系统图标。
func readingSymbol(_ key: String) -> String {
    if key.hasSuffix(".temperature") { "thermometer.medium" }
    else if key.hasSuffix(".relative-humidity") { "humidity" }
    else if key.hasSuffix(".illumination") { "sun.max" }
    else { "aqi.medium" }
}

func categoryName(_ category: String) -> String? {
    switch category {
    case "light": "灯具"
    case "switch": "墙壁开关"
    case "outlet": "插座"
    case "air-conditioner": "空调"
    case "fan": "风扇"
    case "curtain": "窗帘"
    case "airer": "晾衣机"
    case "vacuum": "扫地机"
    default: nil
    }
}
