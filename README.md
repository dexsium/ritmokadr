# Ритмокадр

Нативный видеоредактор для iPhone с iOS 17 и новее. SwiftUI, AVFoundation, Core Image и опциональные модели Core ML. Монтаж и экспорт работают с локальными копиями медиа. Для импорта из iCloud исходник должен быть доступен на устройстве.

## Запуск на iPhone

1. Откройте `Ritmokadr.xcodeproj` в Xcode 27.
2. Выберите схему `Ritmokadr`. В параметрах Signing & Capabilities укажите свою команду Apple и уникальный Bundle ID.
3. Подключите iPhone и выберите его целью запуска. При необходимости включите на телефоне Developer Mode. Нажмите Run.
4. Создайте проект. Импортируйте видео из «Фото» и музыку из «Файлов». Для снижения размера конечного файла начните с `1080p H.264 · SDR`.

## GitHub Actions и TestFlight

GitHub Actions использует Xcode 27 и SDK iOS 27. Минимальная версия iOS для установки приложения — 17. Apple вводит обязательное использование SDK iOS 27 для загрузок с апреля 2027 года. [Требования Apple](https://developer.apple.com/app-store/submitting/)

`.github/workflows/ios.yml` собирает приложение на macOS и запускает его в симуляторе для pull request и коммитов в `main`. После успешного запуска отдельный job подписывает сборку и автоматически загружает её в App Store Connect. Для этого создайте отдельное приложение «Ритмокадр» в App Store Connect с таким же Bundle ID, как у профиля. Bundle ID в проекте `com.dexsium.ritmokadr` выбран как начальное значение и заменяется переменной релизной сборки.

Создайте GitHub Environment `testflight` и заполните его переменные и секреты.

| Имя | Где задать | Значение |
|---|---|---|
| `TESTFLIGHT_ENABLED` | Repository variable | `true`, включает публикацию из `main` |
| `IOS_BUNDLE_ID` | Environment variable | Bundle ID «Ритмокадра» |
| `APPLE_TEAM_ID` | Environment variable | Apple Developer Team ID |
| `DISTRIBUTION_P12_BASE64` | Environment secret | Apple Distribution P12 с закрытым ключом, в base64 |
| `DISTRIBUTION_P12_PASSWORD` | Environment secret | Пароль P12 |
| `APPSTORE_PROFILE_BASE64` | Environment secret | App Store Connect provisioning profile «Ритмокадра», в base64 |
| `ASC_API_KEY_ID` | Environment secret | ID ключа App Store Connect |
| `ASC_API_ISSUER_ID` | Environment secret | Issuer ID командного ключа |
| `ASC_API_KEY_P8_BASE64` | Environment secret | Файл командного ключа P8 в base64 |

Для ручного запуска выберите ветку `main` в Actions. После загрузки сборка пройдёт обработку Apple. Для автоматической раздачи назначьте в TestFlight внутреннюю группу с включённым автоматическим распространением. Правила внешнего тестирования задаются в App Store Connect. Схема подписания описана в [GitHub Docs](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications), загрузка в [документации Apple](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds).

## 4K и модели

Меню «Экспорт» переключает профиль предпросмотра и файла. `4K HEVC Main10 · SDR` использует Rec.709, `4K HEVC Main10 · HDR источника` читает теги исходных дорожек и выбирает HLG либо PQ по первому HDR-клипу. Вертикальный профиль имеет размер 2160×3840, горизонтальный 3840×2160. Квадрат вписывается в 3840×2160. Масштаб 100% показывает кадр целиком, ручной масштаб остаётся монтажным инструментом. Для проекта со смешанным FPS используется частота первого видеоклипа либо явный выбор пользователя.

Сборка с Core ML использует модели с фиксированным RGB-входом 256×256 и входом и выходом `input` и `output`. Скрипт `scripts/convert_models.py` конвертирует локальные веса. Он рассчитан на совместимый набор Python, PyTorch, torchvision, BasicSR, Real-ESRGAN и coremltools.

```bash
python scripts/convert_models.py --x2 path/RealESRGAN_x2plus.pth --x4 path/realesr-general-x4v3.pth --output Models
```

GitHub Actions проверяет SHA‑256 официальных весов Real-ESRGAN, конвертирует их и добавляет неизменённый пакет PiperSR из закреплённого коммита. Локально выполните `scripts/prepare_models.sh` с Python 3.11. В настройках экспорта доступны ручные модели, предварительный выбор «Авто», обработка проекта или выбранных клипов и сравнение в движении. Для HDR можно сохранить цвет без ИИ либо выбрать 4K SDR и применить модель. [Релизы Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN/releases) · [Лицензия весов PiperSR](https://github.com/ModelPiper/PiperSR/blob/master/MODEL_LICENSE)

Системная модель Apple использует VideoToolbox на совместимом физическом устройстве с iOS 26 или новее. Для неё приложение должно оставаться открытым во время обработки. Проверки производительности и качества перечислены в отчёте. [Документация Apple](https://developer.apple.com/documentation/videotoolbox/vtsuperresolutionscalerconfiguration)

См. [таблицу соответствия](docs/feature-matrix.md) и [отчёт о проверках](docs/verification.md).
