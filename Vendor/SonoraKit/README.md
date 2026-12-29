# SonoraKit для iOS

Swift Package для плеера с медиатекой Sonora. Минимум iOS 16, Swift 5.9, Xcode 15. Внешних зависимостей нет. Пакет умеет открыть вход Clavis ID, получить каталог и обложки, подготовить оригинальный FLAC для AVPlayer и управлять Raspberry Pi.

## Демо в Trackfold

Этот репозиторий включает пакет SonoraKit, тестовые ресурсы и модель примера. Для проверки откройте [проект Trackfold](../../MediaPlayer.xcodeproj), выберите схему **MediaPlayer** и запустите её на Mac или симуляторе iPhone. В **Music Source → Sonora** выберите **Try Offline Demo**. Подробные шаги описаны в [руководстве по Sonora](../../Docs/Sonora.md).

Встроенное демо использует трек *Tide* и имитацию Raspberry Pi. Для работы с реальной медиатекой выйдите из демо и нажмите **Sign in with Clavis ID**. В этом режиме команды пульта действуют дома. Владелец сервера отдельно разрешает доступ к музыке и пульту.

## Подключение к своему плееру

1. Скопируйте папку пакета в проект, сохранив структуру. В Xcode откройте **File → Add Package Dependencies → Add Local…** и выберите каталог с [Package.swift](Package.swift). Подключите к приложению только продукт **SonoraKit**. Тестовые ресурсы находятся в отдельном продукте **SonoraDemoSupport**.
2. В **Target → Info → URL Types** добавьте URL Scheme `me.mlnn.music`. Примеры настройки есть в файлах Trackfold для [iOS](../../MediaPlayer/Info-iOS.plist) и [macOS](../../Info-macOS.plist). Сервер возвращает управление на `me.mlnn.music:/oauth/callback` с одной косой чертой. Схема выделена этой интеграции. Не держите одновременно установленными демо и другой клиент с той же схемой. Для отдельного клиента нужен согласованный с сервером адрес возврата.
3. Создайте один `SonoraClient` на приложение. Передавайте ему активный UIWindow при явном входе. Токен хранится в Keychain этого приложения. Пакет сам проверяет state, делает обмен PKCE и добавляет Bearer к каждому запросу. Секреты S3 и параметры tenant в приложении не используются.
4. Передайте полученный `AVPlayerItem` своему AVPlayer. Плеер по-прежнему управляет аудиосессией, фоновым режимом, очередью на телефоне и системными кнопками. См. [модель примера](Example/Model/PlayerModel.swift) и [реализацию в Trackfold](../../MediaPlayer/Features/Sonora/SonoraPlayback.swift).

```swift
import UIKit
import AVFoundation
import SonoraKit

@MainActor
final class MusicSource {
    let client = SonoraClient()
    let player = AVPlayer()

    func connect(window: UIWindow) async throws -> [Track] {
        if try await !client.isSignedIn() {
            try await client.signIn(presenting: window)
        }
        return try await client.library()
    }

    func playOnPhone(_ track: Track) async throws {
        let item = try await client.playerItem(for: track)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        player.replaceCurrentItem(with: item)
        player.play()
    }

    func signOut() async throws {
        player.pause()
        player.replaceCurrentItem(with: nil)
        try await client.logout()
    }
}
```

Возвращение из `playerItem` означает, что проверены метаданные потока. Наблюдайте за `AVPlayerItem.status` и ошибками AVPlayer во время воспроизведения. Перемотка работает через обычный `player.seek(to:)`. Для собственного декодера используйте `let info = try await client.streamInfo(for: track)` и `let data = try await client.read(0..<4, from: info)`. Диапазон в Swift полуоткрытый, максимум 1 МиБ за вызов. Для FLAC первые четыре байта равны `fLaC`. Объект `StreamInfo` относится к одной версии файла и одному сеансу. При потере соединения, тайм-ауте или 429 с короткой задержкой чтение повторяется до двух раз с теми же Range и If-Range. При смене сеанса создайте новый item.

## Методы и HTTP

| Вызов | Маршрут | Результат |
|---|---|---|
| `signIn(presenting:)` | GET /auth/mobile и POST /api/v1/session | Системный браузер и сохранённый сеанс |
| `isSignedIn()` | Локальная проверка | Есть сеанс с действующим сроком. Сервер может отозвать его раньше |
| `library()` | GET /api/v1/library | [Track], группировка по folder |
| `cover(for:)` | GET /api/v1/cover/{id} | Data? для UIImage. При пустом cover вернётся nil |
| `playerItem(for:)` | HEAD и GET /api/v1/tracks/{id}/stream | AVPlayerItem с авторизованными запросами по диапазонам |
| `playerState()` | GET /api/v1/state | PlayerState с очередью и revision |
| `send(_:using:requestID:)` | POST /api/v1/control | При успехе перечитайте состояние |
| `logout()` | POST /auth/logout | Локальный сеанс очищается до сетевого запроса |

Все сетевые методы используют `async throws`. Объявления типов собраны в [Types.swift](Sources/SonoraKit/Types.swift). [OpenAPI](API/openapi.yaml) и [описание HTTP](API/README.md) пригодятся для диагностики и других платформ.

## Команды пульта

Покажите пользователю актуальную очередь. Отправляйте команду с тем снимком, который он видел. При `state == .offline` отключите пульт. При `foreign == true` доступна только замена очереди после явного подтверждения.

```swift
// Вызов из обработчика подтверждённого действия пользователя.
func playOnPi(_ track: Track, client: SonoraClient,
              displayed: PlayerState, confirmedReplacement: Bool) async throws -> PlayerState {
    let command = PiCommand.play(tracks: [track.id], replaceForeign: confirmedReplacement)
    let id = UUID()
    try await client.send(command, using: displayed, requestID: id)
    return try await client.playerState()
}
```

Поддержаны `.play(tracks:startAt:replaceForeign:)`, `.add(tracks:)`, `.jump(position:)`, `.remove(position:)`, `.playNext(position:)`, `.seek(seconds:)`, `.previous`, `.next`, `.pause`, `.resume`, `.stop`. Позиции начинаются с нуля. Передавайте от 1 до 300 ID за раз. Сервер ограничивает суммарную очередь 2500 треками, включая временно добавленные при замене.

При неопределённом результате команды сначала проверьте состояние. Для повтора в течение двух минут сохраните исходные команду, снимок и UUID. После перезапуска сервера кэш повторов теряется. SDK сам команду не повторяет.

## Ошибки

| Событие | Действие приложения |
|---|---|
| CancellationError | Пользователь закрыл окно или задача отменена |
| signInRequired, 401 | Остановите AVPlayer, очистите данные пользователя в интерфейсе, предложите вход. Автообновления токена нет |
| forbidden, 403 | Проверьте право доступа у владельца. Отказ в браузере может остаться на странице Clavis |
| notFound, streamChanged, invalidRange | Обновите каталог и создайте новый item. Не склеивайте разные версии файла |
| conflict, 409 | Обновите пульт и дождитесь нового действия |
| rateLimited, 429 | Учитывайте retryAfter в секундах, при его отсутствии увеличивайте интервал |
| serviceUnavailable, server(502), URLError | Проверьте сеть и состояние пульта перед повтором. Если logout не дошёл до сервера, серверная сессия может остаться действительной до истечения срока |
| keychain, invalidResponse, DecodingError | Покажите ошибку. Не записывайте заголовки, callback и тело ответа авторизации в логи |

## Автономные тесты

В каталоге пакета выполните `swift test` на Mac с Xcode. Тесты используют изолированные данные. Они проверяют контракт HTTP, вход, отмену, смену сессии, повторы команд, обработку FLAC через AVFoundation и перемотку. Они не требуют доступа к реальному серверу и не управляют Raspberry Pi.
