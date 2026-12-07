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

Для сборки с экспериментальным Core ML подготовьте обе модели с фиксированным входом RGB 128×128 и имён входа и выхода `input` и `output`. Скрипт `scripts/convert_models.py` конвертирует локальные веса. Он рассчитан на совместимый набор Python, PyTorch, torchvision, BasicSR, Real-ESRGAN и coremltools. Конвертация здесь не запускалась.

```bash
python scripts/convert_models.py --x2 path/RealESRGAN_x2plus.pth --x4 path/realesr-general-x4v3.pth --output Models
```

Для локальной сборки и GitHub Actions используйте один и тот же каталог `Models` с двумя `.mlpackage` и `NOTICE.txt`, в котором указаны разрешение на распространение, лицензии и атрибуция. В архив проекта веса не входят. Сборка с обеими моделями показывает настройку силы для клипа и проекта в профиле 4K SDR. Для HDR доступны 4K HDR без Core ML или явное преобразование в SDR с Core ML. У Real-ESRGAN репозиторий кода под BSD-3-Clause, условия конкретных весов проверяются перед включением в релиз. [Модели и релизы Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN/releases)

См. [таблицу соответствия](docs/feature-matrix.md) и [отчёт о проверках](docs/verification.md).
