import Foundation
import Testing
@testable import NoMakeUpKit

/// 테스트마다 따로 쓰고 지우는 UserDefaults.
private func freshDefaults() -> (UserDefaults, String) {
    let suite = "nomakeup.tests.\(UUID().uuidString)"
    return (UserDefaults(suiteName: suite)!, suite)
}

@Suite("프리셋 저장소")
struct PresetStoreTests {
    @Test("저장·다시 열기·삭제")
    func roundTrip() throws {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = BeautyParams(faceWidth: -0.4, eyeSize: 0.3, lipColor: 0.5)
        let store = PresetStore(defaults: defaults)
        let saved = try store.save(name: "  회의용 ", params: a)
        try store.save(name: "가벼운", params: BeautyParams(skinSmooth: 0.4))
        #expect(saved.name == "회의용", "앞뒤 공백은 뺀다")

        let reopened = PresetStore(defaults: defaults)
        #expect(reopened.presets.map(\.name) == ["가벼운", "회의용"], "이름 순")
        #expect(reopened.presets.last?.params == a)
        #expect(reopened.preset(matching: a)?.id == saved.id)

        reopened.delete(id: saved.id)
        #expect(PresetStore(defaults: defaults).presets.map(\.name) == ["가벼운"])
    }

    @Test("같은 이름은 덮어쓴다 (대소문자 무시, id 유지)")
    func overwrite() throws {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PresetStore(defaults: defaults)
        let first = try store.save(name: "Zoom", params: BeautyParams(eyeSize: 0.1))
        #expect(store.contains(name: "zoom "))
        let second = try store.save(name: "zoom", params: BeautyParams(eyeSize: 0.9))
        #expect(store.presets.count == 1)
        #expect(second.id == first.id)
        #expect(store.presets[0].params.eyeSize == 0.9)
    }

    @Test("빈 이름·너무 긴 이름은 거절")
    func invalidNames() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PresetStore(defaults: defaults)
        #expect(throws: PresetError.emptyName) { try store.save(name: "   ", params: BeautyParams()) }
        #expect(throws: PresetError.nameTooLong(max: PresetStore.maxNameLength)) {
            try store.save(name: String(repeating: "가", count: PresetStore.maxNameLength + 1), params: BeautyParams())
        }
        #expect(store.presets.isEmpty)
    }

    @Test("마지막 값 자동 복원")
    func lastParams() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PresetStore(defaults: defaults).lastParams == nil)
        let p = BeautyParams(faceSize: -0.2, noseWidth: -0.5, eyeBrightness: 0.3)
        PresetStore(defaults: defaults).saveLast(p)
        #expect(PresetStore(defaults: defaults).lastParams == p)
    }

    @Test("옛 버전 프리셋 (새 슬라이더 키 없음) 은 새 값 0 으로 열린다")
    func olderSchema() throws {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = #"[{"id":"\#(UUID().uuidString)","name":"옛것","params":{"faceWidth":-0.5,"eyeSize":0.2}}]"#
        defaults.set(Data(json.utf8), forKey: PresetStore.presetsKey)
        let store = PresetStore(defaults: defaults)
        let params = try #require(store.presets.first?.params)
        #expect(params == BeautyParams(faceWidth: -0.5, eyeSize: 0.2))
        #expect(store.loadError == nil)
    }

    @Test("읽지 못한 데이터는 지우지 않고 백업으로 옮긴다")
    func corruptDataIsKept() throws {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let garbage = Data("not json".utf8)
        defaults.set(garbage, forKey: PresetStore.presetsKey)
        let store = PresetStore(defaults: defaults)
        #expect(store.presets.isEmpty)
        #expect(store.loadError != nil)
        try store.save(name: "새것", params: BeautyParams())
        let backups = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(PresetStore.presetsKey + ".unreadable") }
        #expect(backups.count == 1)
        #expect(backups.first?.value as? Data == garbage)
    }
}
