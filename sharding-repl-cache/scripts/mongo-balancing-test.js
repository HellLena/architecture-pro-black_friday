const dbName = "somedb";
const targetDb = db.getSiblingDB(dbName);
const configDb = db.getSiblingDB("config");

print("=== 1. Настройка тестовых параметров балансировщика (chunksize = 1 MB) ===");
configDb.settings.updateOne(
    { _id: "balancer" },
    { $unset: { activeWindow: "" } }
);
configDb.settings.updateOne(
    { _id: "chunksize" },
    { $set: { value: 1 } },
    { upsert: true }
);
sh.setBalancerState(true);
sh.enableBalancing(`${dbName}.orders`);

print("=== 2. Генерация и вставка 5 000 тестовых документов (~5 МБ) ===");
const payload = "x".repeat(1000);
const docs = [];
for (let i = 0; i < 5000; i++) {
    docs.push({
        user_id: "test_user_" + String(i).padStart(5, "0"),
        created_at: new Date(),
        is_balancer_test: true,
        data: payload
    });
}
targetDb.orders.insertMany(docs);
print("Вставка завершена. Текущее распределение по чанкам:");
print(targetDb.orders.getShardDistribution());

print("Ожидание 15 секунд для работы балансировщика...");
sleep(15000);

print("=== 3. Проверка распределения чанков и документов ===");
print(targetDb.orders.getShardDistribution());

print("=== 4. История автоматических split и moveChunk ===");
const logs = configDb.changelog
    .find(
        { ns: `${dbName}.orders`, what: { $in: ["split", "moveChunk.commit"] } },
        { _id: 0, time: 1, what: 1, "details.from": 1, "details.to": 1 }
    )
    .sort({ time: -1 })
    .limit(10)
    .toArray();
printjson(logs);

print("=== 5. Очистка тестовых данных и возврат chunksize = 64 MB ===");
targetDb.orders.deleteMany({ is_balancer_test: true });
configDb.settings.updateOne(
    { _id: "chunksize" },
    { $set: { value: 64 } }
);

print("Тест завершен, настройки возвращены в исходное состояние!");
