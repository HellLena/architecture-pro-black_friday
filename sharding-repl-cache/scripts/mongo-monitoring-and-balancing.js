// =========================================================
// ЧАСТЬ 1: Создание пользователя мониторинга для Prometheus
// =========================================================
const adminDb = db.getSiblingDB("admin");

if (!adminDb.getUser("prometheus_exporter")) {
    adminDb.createUser({
        user: "prometheus_exporter",
        pwd: "password",
        roles: [
            { role: "clusterMonitor", db: "admin" },
            { role: "read", db: "local" }
        ]
    });
    print("Пользователь prometheus_exporter создан.");
} else {
    print("Пользователь prometheus_exporter уже существует.");
}

// =========================================================
// ЧАСТЬ 2: Настройка автобалансировки и предразбиения чанков
// =========================================================
const configDb = db.getSiblingDB("config");

// 1. Включаем балансировщик и задаем окно работы (например, круглосуточно или ночью)
sh.setBalancerState(true);

configDb.settings.updateOne(
    { _id: "balancer" },
    {
        $set: {
            // Выбираем окно не в часы пиковой нагрузки
            activeWindow: { start: "01:00", stop: "06:00" },
            attemptToBalanceJumboChunks: true // Разрешить попытки балансировки крупных чанков
        }
    },
    { upsert: true }
);

// 2. Устанавливаем целевой размер чанка (по умолчанию 128 МБ; для тестов/быстрого срабатывания можно 32–64 МБ)
configDb.settings.updateOne(
    { _id: "chunksize" },
    { $set: { value: 64 } },
    { upsert: true }
);

// 3. Включаем авто-балансировку для каждой конкретной коллекции
sh.enableBalancing("somedb.orders");
sh.enableBalancing("somedb.products");
sh.enableBalancing("somedb.carts");

print("Балансировщик и автораспределение чанков настроены!");
