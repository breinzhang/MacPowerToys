import SwiftUI

public struct DictationSettingsView<Services: View>: View {
    @Binding private var enabled: Bool
    @Binding private var polish: Bool
    private let services: Services

    public init(enabled: Binding<Bool>, polish: Binding<Bool>, @ViewBuilder services: () -> Services) {
        _enabled = enabled
        _polish = polish
        self.services = services()
    }

    public var body: some View {
        Form {
            Section {
                Toggle("启用语音输入", isOn: $enabled)
                Toggle("松开后润色", isOn: $polish)
            } footer: {
                Text("按住语音输入快捷键说话。文件型识别服务会重复上传重叠音频，可能产生重复计费。开启润色后，松开时会将本次转写发送给润色服务一次。")
            }
            services
        }
        .formStyle(.grouped)
    }
}
