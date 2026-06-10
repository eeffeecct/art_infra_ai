# art-visor — запуск и деплой

Система из 5 контейнеров: **backend** (Java/Spring API), **worker** (Python/ML),
**postgres** (+pgvector), **minio** (картинки), **rabbitmq** (очередь).
Фронтенд — в отдельном репозитории, общается с backend по HTTP (см. `FRONTEND_API.md`).

```
Браузер ──HTTP──> backend ──> postgres / minio / rabbitmq ──> worker
```

---

## 1. Запуск локально (всё в Docker, одной командой)

Требуется Docker Desktop.

```bash
cd art-infrastructure
cp .env.example .env        # если .env ещё нет; впишите свои значения
docker compose up -d --build
```

Что произойдёт:
1. Поднимутся postgres, rabbitmq, minio (с healthcheck).
2. `createbuckets` создаст бакеты `uploads` и `dataset` (если их нет).
3. Соберётся и запустится backend (порт **8080**) и worker.
4. **При первом старте worker скачает модель CLIP (~1.7 ГБ)** в том `hf_cache`.
   Дождитесь в логах строки `Worker is waiting for messages`:
   ```bash
   docker compose logs -f worker
   ```

Проверка, что backend жив:
```bash
curl http://localhost:8080/actuator/health   # {"status":"UP"}
```

> Репозитории `art-backend-ai`, `art-python-ai`, `art-infrastructure` должны лежать
> рядом (siblings) — compose собирает образы из `../art-backend-ai` и `../art-python-ai`.

> Существующие данные не теряются: имена томов прежние, а init-SQL (`initdb/01-schema.sql`)
> выполняется только на ПУСТОМ томе postgres. На вашей текущей БД схема не перезапишется,
> а таблица `users` до-создастся автоматически (локальный профиль использует `ddl-auto: update`).

Остановить: `docker compose down` (данные сохранятся в томах). Удалить и данные: `docker compose down -v` (**осторожно!**).

---

## 2. Переменные окружения (`art-infrastructure/.env`)

| Переменная | Назначение |
|---|---|
| `POSTGRES_DB/USER/PASSWORD` | доступ к БД |
| `RABBITMQ_DEFAULT_USER/PASS` | доступ к брокеру |
| `MINIO_ROOT_USER/PASSWORD` | доступ к хранилищу |
| `JWT_SECRET` | подпись JWT-токенов, **минимум 32 символа** |
| `CORS_ALLOWED_ORIGINS` | URL фронтенда (через запятую) |
| `MINIO_PUBLIC_HOST` | хост, по которому **браузер** грузит картинки (`localhost` локально; IP/домен сервера в проде) |
| `BACKEND_IMAGE`, `WORKER_IMAGE` | только для прод-compose: ссылки на образы в реестре |

⚠️ `.env` уже в `.gitignore` (и в backend тоже). **Никогда не коммитьте реальный `.env`.**
Перед продом смените все пароли и `JWT_SECRET` — текущие значения были в открытом виде.

---

## 3. Деплой на сервер (VPS)

### 3.1. Подготовка сервера
1. Арендуйте Linux-сервер (Ubuntu), установите Docker + docker compose.
2. Склонируйте на сервер репозиторий `art-infrastructure` (только он нужен на сервере):
   ```bash
   git clone <art-infrastructure repo> && cd art-infrastructure
   cp .env.example .env
   ```
3. Заполните `.env` боевыми значениями:
   - новые надёжные пароли и `JWT_SECRET`;
   - `MINIO_PUBLIC_HOST=<публичный IP или домен сервера>`;
   - `CORS_ALLOWED_ORIGINS=<URL задеплоенного фронтенда>`;
   - `BACKEND_IMAGE` / `WORKER_IMAGE` — ссылки на ваши образы в GHCR
     (например `ghcr.io/<ваш-логин>/art-backend-ai:latest`).

### 3.2. Перенос данных (artworks + картинки)
Сервер стартует с пустой БД и пустым MinIO. Нужно перенести то, что уже есть локально.

**База (таблица `artworks` с векторами):**
```bash
# локально — выгрузить только данные artworks
docker exec art-postgres pg_dump -U <user> -d <db> --data-only -t artworks -Fc -f /tmp/artworks.dump
docker cp art-postgres:/tmp/artworks.dump ./artworks.dump
# перенести файл на сервер (scp), затем на СЕРВЕРЕ (postgres уже поднят, схема создана init-SQL):
docker cp artworks.dump art-postgres:/tmp/
docker exec art-postgres pg_restore -U <user> -d <db> --data-only -t artworks /tmp/artworks.dump
```

**Картинки (бакет `dataset` в MinIO)** — через клиент `mc`:
```bash
mc alias set local  http://localhost:9000        <MINIO_USER> <MINIO_PASS>   # ваш локальный
mc alias set server http://<IP сервера>:9000      <MINIO_USER> <MINIO_PASS>   # сервер
mc mirror local/dataset server/dataset            # 56k картинок — займёт время
```
> `users` и `analysis_tasks` переносить не нужно — они наполнятся на сервере сами.

### 3.3. Запуск
```bash
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
```
Backend будет на `http://<сервер>:8080`, MinIO на `:9000`. Для HTTPS поставьте перед backend
обратный прокси (nginx/Caddy) — опционально для демо.

---

## 4. Автодеплой через GitHub Actions

В каждом из двух репозиториев есть workflow:
- `art-backend-ai/.github/workflows/maven.yml` — собирает jar, образ, пушит в GHCR, деплоит backend.
- `art-python-ai/.github/workflows/ci-cd.yml` — собирает образ воркера, пушит в GHCR, деплоит worker.

**Как это работает:** `push` в `main` → GitHub собирает Docker-образ → публикует в GHCR
(`ghcr.io/<вы>/...`) → заходит по SSH на сервер → `docker compose -f docker-compose.prod.yml pull && up -d`.
Репозитории независимы: у каждого свой pipeline; фронтендер настраивает свой отдельно.

**Секреты репозитория** (Settings → Secrets and variables → Actions) — нужны в ОБОИХ репо:

| Секрет | Значение |
|---|---|
| `SSH_HOST` | IP/домен сервера |
| `SSH_USER` | пользователь SSH (напр. `deploy` или `root`) |
| `SSH_KEY` | приватный SSH-ключ (публичный — в `~/.ssh/authorized_keys` на сервере) |
| `DEPLOY_DIR` | путь к `art-infrastructure` на сервере |

`GITHUB_TOKEN` создаётся автоматически (права на push образа уже выданы в workflow).

**Доступ сервера к образам GHCR:** образы приватные по умолчанию. Либо сделайте пакеты
публичными (GitHub → Packages → Package settings → Change visibility), либо на сервере
выполните `docker login ghcr.io` с Personal Access Token (scope `read:packages`).

---

## 5. Чек-лист перед показом / продом
- [ ] Сменены все пароли и `JWT_SECRET` в `.env` на сервере.
- [ ] `MINIO_PUBLIC_HOST` = публичный адрес сервера (иначе картинки не загрузятся в браузере).
- [ ] `CORS_ALLOWED_ORIGINS` = реальный URL фронтенда.
- [ ] Перенесены `artworks` (БД) и бакет `dataset` (MinIO).
- [ ] `curl http://<сервер>:8080/actuator/health` отвечает `UP`.
- [ ] (Желательно) фаервол: наружу только нужные порты; консоли 15672/9001 — закрыть или под VPN.
