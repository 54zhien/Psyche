import SwiftUI
import UIKit

/// The same parser and native components used in chat. These examples do not
/// require credentials or a model, and never use persisted interaction state.
struct PsycheUIExamples: View {
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Text("Try these sample replies offline. Copy a prompt to ask your own model in a chat.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                    if let card = PsycheUICard.parse(sample.json) {
                        Example(prompt: sample.prompt, card: card)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Interactive examples")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(uiColor: .systemBackground))
    }

    private struct Example: View {
        let prompt: String
        let card: PsycheUICard
        @State private var state = PsycheUIState()
        @State private var copied = false

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: prompt).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        UIPasteboard.general.string = prompt
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(copied ? Text("Copied") : Text("Copy prompt"))
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { copied = false }
                    }
                }
                PsycheUICardView(card: card, state: $state)
            }
        }
    }

    private var samples: [(prompt: String, json: String)] {
        if locale.language.languageCode?.identifier == "zh" || Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true {
            return [
                ("对比三位 Bot 的杭州两日游方案，按两人花费排序。", #"{"v":1,"kind":"comparison","title":"杭州两日游 · 两人预算","unit":"元","items":[{"label":"阿澈 · 运河小巷","detail":"步行约 8 公里。沿运河散步，第二天逛桥西的博物馆。","value":1080},{"label":"小满 · 西湖漫游","detail":"步行约 11 公里。住在湖边，傍晚坐船看落日。","value":1460},{"label":"松子 · 龙井茶园","detail":"步行约 4 公里。打车去茶园，在村里住一晚。","value":1840}]}"#),
                ("用交互图表展示本周一到周五每天的阅读时长，分别是 20、35、25、50、40 分钟。", #"{"v":1,"kind":"chart","title":"本周阅读时长","unit":"分钟","items":[{"label":"周一","value":20},{"label":"周二","value":35},{"label":"周三","value":25},{"label":"周四","value":50},{"label":"周五","value":40}]}"#),
                ("为周末出行做一份可以勾选的行前清单。", #"{"v":1,"kind":"checklist","title":"出发前","items":[{"label":"确认车次与入住时间"},{"label":"带上证件和充电器"},{"label":"下载离线地图"},{"label":"检查天气，备好雨具"}]}"#),
                ("做一个旅行预算计算器，住宿 520 元、餐饮 360 元、交通游玩 200 元，三项可调。", #"{"v":1,"kind":"calculator","title":"两人旅行预算","unit":"元","operation":"sum","parameters":[{"label":"住宿","min":0,"max":2000,"step":20,"initial":520,"unit":"元"},{"label":"餐饮","min":0,"max":1000,"step":20,"initial":360,"unit":"元"},{"label":"交通与游玩","min":0,"max":1000,"step":20,"initial":200,"unit":"元"}]}"#),
                ("分步骤讲解平均速度，再给我一道能选答案的小测验。", #"{"v":1,"kind":"knowledge","title":"平均速度","items":[{"label":"先合计路程","detail":"把各段经过的路程相加，单位保持一致。"},{"label":"再合计时间","detail":"算出这段行程从出发到结束的总时间，包含中途停留。"},{"label":"最后相除","detail":"平均速度等于总路程除以总时间。"}],"quiz":{"question":"6 公里走了 2 小时，平均速度是多少？","choices":["2 公里/小时","3 公里/小时","6 公里/小时"],"answer":1,"explanation":"6 ÷ 2 = 3 公里/小时。 "}}"#)
            ]
        }
        return [
            ("Compare three weekend plans from the group by total cost for two.", #"{"v":1,"kind":"comparison","title":"Weekend for two","unit":"USD","items":[{"label":"River walk","value":150,"detail":"A walk along the canal and an afternoon at the museum."},{"label":"Lake cruise","value":210,"detail":"Stay by the lake and take a sunset cruise."},{"label":"Tea garden","value":260,"detail":"A quiet afternoon in the hills with less walking."}]}"#),
            ("Chart my reading time from Monday to Friday. I read for 20, 35, 25, 50 and 40 minutes.", #"{"v":1,"kind":"chart","title":"Reading time","unit":"min","items":[{"label":"Mon","value":20},{"label":"Tue","value":35},{"label":"Wed","value":25},{"label":"Thu","value":50},{"label":"Fri","value":40}]}"#),
            ("Make a checklist for a weekend trip.", #"{"v":1,"kind":"checklist","title":"Before leaving","items":[{"label":"Check departure and check-in times"},{"label":"Pack IDs and chargers"},{"label":"Download offline maps"},{"label":"Check the weather"}]}"#),
            ("Make a travel budget with adjustable lodging, meals and transport costs of $90, $60 and $40.", #"{"v":1,"kind":"calculator","title":"Trip budget","unit":"USD","operation":"sum","parameters":[{"label":"Lodging","min":0,"max":300,"step":5,"initial":90,"unit":"USD"},{"label":"Meals","min":0,"max":150,"step":5,"initial":60,"unit":"USD"},{"label":"Transport","min":0,"max":150,"step":5,"initial":40,"unit":"USD"}]}"#),
            ("Teach me how to calculate average speed step by step and give me a quiz.", #"{"v":1,"kind":"knowledge","title":"Average speed","items":[{"label":"Add the distances","detail":"Use the same unit for each leg."},{"label":"Find elapsed time","detail":"Include any stops."},{"label":"Divide","detail":"Divide the total distance by the total time."}],"quiz":{"question":"If you walk 6 km in 2 hours, what is your average speed?","choices":["2 km/h","3 km/h","6 km/h"],"answer":1,"explanation":"6 divided by 2 is 3 km/h."}}"#)
        ]
    }
}
