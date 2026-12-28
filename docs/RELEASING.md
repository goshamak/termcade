# Как проверить Termcade и выпустить релиз

Порядок работы: локальные проверки перед коммитом, CI на ветках и PR, затем
архивы и GitHub Release только по тегу версии. Для установки игры получателю
нужен распакованный архив, а не исходники или Rust/Lua.

## Локально

```sh
./scripts/check.sh
```

Команда проверяет форматирование, Clippy и Rust-тесты. Если установлен
`lua5.4`, `lua54` или задан путь `LUA54`, она также запускает тесты правил
Lua. Для разработчиков без отдельного Lua этот дополнительный этап пропускается.
Полные проверки в GitHub включают Lua и Linux PTY.

Включить проверку перед коммитом в этом клоне:

```sh
git config --local --get core.hooksPath
git config --local core.hooksPath .githooks
```

Если первая команда уже выводит настроенный путь, не заменяйте его вслепую:
подключите `scripts/check.sh` из существующего pre-commit. Hook проверяет
рабочее дерево, а CI проверяет уже отправленный коммит. Выключить добавленную
настройку можно командой `git config --local --unset core.hooksPath`.

## Подключить свой GitHub

Проект можно хранить и выпускать в приватном репозитории. Создайте пустой
репозиторий в своём аккаунте с нужным уровнем доступа. Из корня Termcade:

```sh
git remote -v
git remote add origin https://github.com/OWNER/REPOSITORY.git
git push -u origin main
```

Замените `OWNER/REPOSITORY` на адрес своего репозитория. Если `origin` уже
существует, сначала проверьте его назначение; не отправляйте код на неизвестный
remote и не делайте force push. После обычного push откройте вкладку
**Actions** и дождитесь зелёного CI. Pull request запускает ту же проверку.
При желании сделайте её обязательной перед merge в настройках защиты ветки.

## Создать выпуск

Версия в `Cargo.toml` и тег должны совпадать: например, `0.1.0` → `v0.1.0`.
Если меняете версию, обновите и `Cargo.lock`, проверьте и закоммитьте изменения.
Пушьте тег только для проверенного коммита, который уже есть на GitHub:

```sh
git status --short
git tag -a v0.1.0 -m 'Termcade 0.1.0'
git push origin v0.1.0
```

Workflow Release собирает Windows x64, Linux x64, macOS Apple Silicon и Intel,
проверяет запуск перед упаковкой и публикует архивы вместе с `SHA256SUMS`
после успешных проверок. В **Actions → Release** видно ход сборки; готовые
файлы находятся в **Releases → нужный тег → Assets**. Внутри бинарник,
каталог `games/`, лицензия и краткая инструкция. На Windows скачивайте
`.zip`, на Linux/macOS — `.tar.gz`. Архивы macOS не подписаны Developer ID. Linux-архив собирается на Ubuntu 24.04; на более старых системах может потребоваться сборка из исходников.

Локально можно собрать архив под текущую систему без публикации, например с Python 3.11 или новее:

```sh
cargo build --release --locked
python3 scripts/package.py --tag v0.1.0 --platform linux-x64 --binary target/release/termcade --output-dir dist
python3 scripts/package.py --checksums --output-dir dist
```
