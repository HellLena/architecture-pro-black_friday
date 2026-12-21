// Переключаемся на целевую базу данных
const dbName = "somedb";
const targetDb = db.getSiblingDB(dbName);

// 1. Включаем шардирование для базы данных
sh.enableSharding(dbName);

// ==========================================
// 1. КОЛЛЕКЦИЯ: orders
// ==========================================
targetDb.createCollection("orders");

// Поисковые индексы (обычные, не unique)
targetDb.orders.createIndex(
  { user_id: 1, created_at: -1 },
  { name: "idx_orders_user_history" }
);

// Индекс для ключа шардирования (Ranged)
targetDb.orders.createIndex(
  { user_id: 1, created_at: 1 },
  { name: "idx_orders_shard_key" }
);

// Шардирование коллекции orders
sh.shardCollection(`${dbName}.orders`, { user_id: 1, created_at: 1 });


// ==========================================
// 2. КОЛЛЕКЦИЯ: products
// ==========================================
targetDb.createCollection("products");

// Индекс для фильтрации по категории и сортировки/диапазона цен
targetDb.products.createIndex(
  { category: 1, price: 1 },
  { name: "idx_products_category_price" }
);

// Multikey-индекс для фильтрации по атрибутам (цвет, размер и т.д.)
targetDb.products.createIndex(
  { "attributes.k": 1, "attributes.v": 1 },
  { name: "idx_products_attributes" }
);

// Индекс для ключа шардирования (Compound Hashed)
targetDb.products.createIndex(
  { category: 1, _id: "hashed" },
  { name: "idx_products_shard_key" }
);

// Шардирование коллекции products
sh.shardCollection(`${dbName}.products`, { category: 1, _id: "hashed" });


// ==========================================
// 3. КОЛЛЕКЦИЯ: carts
// ==========================================
targetDb.createCollection("carts");

// Partial-индекс для активной корзины авторизованного пользователя
targetDb.carts.createIndex(
  { user_id: 1, status: 1 },
  {
    name: "idx_carts_active_user",
    partialFilterExpression: {
      status: "active",
      user_id: { $type: "objectId" }
    }
  }
);

// Partial-индекс для активной корзины гостя
targetDb.carts.createIndex(
  { session_id: 1, status: 1 },
  {
    name: "idx_carts_active_session",
    partialFilterExpression: {
      status: "active",
      session_id: { $type: "string" }
    }
  }
);

// TTL-индекс для автоматического удаления просроченных корзин
targetDb.carts.createIndex(
  { expires_at: 1 },
  {
    name: "idx_carts_ttl",
    expireAfterSeconds: 0
  }
);

// Индекс для ключа шардирования (Hashed)
targetDb.carts.createIndex(
  { _id: "hashed" },
  { name: "idx_carts_shard_key" }
);

// Шардирование коллекции carts
sh.shardCollection(`${dbName}.carts`, { _id: "hashed" });

print("Инициализация коллекций, индексов и шардирования успешно завершена!");
