// 프리셋: 이름 붙인 보정 값 묶음 + 마지막 슬라이더 값 자동 복원 (설계 4.6).
//
// UserDefaults 에 JSON 으로 둔다. BeautyParams 는 없는 키를 0 으로 읽으므로
// 슬라이더가 늘어난 새 버전도 옛 프리셋을 그대로 연다.
// 읽기에 실패한 원본은 지우지 않고 따로 옮겨 둔다 (다음 저장이 덮어써 영영 잃지 않게).
//
// 스레드: UI(메인)에서만 쓴다. Sendable 이 아니다.

import Foundation

public struct Preset: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var params: BeautyParams

    public init(id: UUID = UUID(), name: String, params: BeautyParams) {
        self.id = id
        self.name = name
        self.params = params
    }
}

public enum PresetError: Error, Equatable, CustomStringConvertible {
    case emptyName
    case nameTooLong(max: Int)

    public var description: String {
        switch self {
        case .emptyName: "이름을 입력해 주십시오."
        case .nameTooLong(let max): "이름은 \(max)자 이하로 입력해 주십시오."
        }
    }
}

public final class PresetStore {
    public static let maxNameLength = 40
    static let presetsKey = "nomakeup.presets.v1"
    static let lastParamsKey = "nomakeup.lastParams.v1"

    private let defaults: UserDefaults
    /// 이름 순 (사람이 보는 정렬).
    public private(set) var presets: [Preset] = []
    /// 저장된 프리셋을 읽지 못했을 때의 안내 (원본은 백업 키로 옮겨 두었다).
    public private(set) var loadError: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: 프리셋

    /// 같은 이름(대소문자·앞뒤 공백 무시)이 있으면 그 프리셋의 값을 바꾼다 (id 유지).
    @discardableResult
    public func save(name rawName: String, params: BeautyParams) throws -> Preset {
        let name = try Self.normalized(rawName)
        let preset: Preset
        if let index = index(named: name) {
            presets[index].params = params
            presets[index].name = name
            preset = presets[index]
        } else {
            preset = Preset(name: name, params: params)
            presets.append(preset)
        }
        sortAndPersist()
        return preset
    }

    public func delete(id: UUID) {
        presets.removeAll { $0.id == id }
        sortAndPersist()
    }

    /// 덮어쓰기 확인용.
    public func contains(name rawName: String) -> Bool {
        guard let name = try? Self.normalized(rawName) else { return false }
        return index(named: name) != nil
    }

    /// 지금 값과 똑같은 프리셋 (화면에 "적용 중" 표시용).
    public func preset(matching params: BeautyParams) -> Preset? {
        presets.first { $0.params == params }
    }

    // MARK: 마지막 값

    public var lastParams: BeautyParams? {
        guard let data = defaults.data(forKey: Self.lastParamsKey) else { return nil }
        return try? JSONDecoder().decode(BeautyParams.self, from: data) // 못 읽으면 기본값으로 시작 (잃을 것이 슬라이더 위치뿐)
    }

    public func saveLast(_ params: BeautyParams) {
        guard let data = try? JSONEncoder().encode(params) else { return } // Float 만 든 구조체라 실패하지 않는다
        defaults.set(data, forKey: Self.lastParamsKey)
    }

    // MARK: 내부

    static func normalized(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PresetError.emptyName }
        guard name.count <= maxNameLength else { throw PresetError.nameTooLong(max: maxNameLength) }
        return name
    }

    private func index(named name: String) -> Int? {
        presets.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.presetsKey) else { return }
        do {
            presets = try JSONDecoder().decode([Preset].self, from: data)
            presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            let backupKey = "\(Self.presetsKey).unreadable.\(Int(Date().timeIntervalSince1970))"
            defaults.set(data, forKey: backupKey)
            defaults.removeObject(forKey: Self.presetsKey)
            loadError = "저장된 프리셋을 읽지 못했습니다. 원본은 '\(backupKey)' 에 보관했습니다. (\(error.localizedDescription))"
        }
    }

    private func sortAndPersist() {
        presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard let data = try? JSONEncoder().encode(presets) else { return } // 문자열·UUID·Float 뿐이라 실패하지 않는다
        defaults.set(data, forKey: Self.presetsKey)
    }
}
