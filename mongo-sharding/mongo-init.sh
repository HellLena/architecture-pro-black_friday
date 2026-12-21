#!/bin/bash

# Функция паузы перед закрытием окна
pause_before_exit() {
  echo ""
  read -p "Нажмите Enter, чтобы закрыть окно..."
}

# Гарантированный вызов паузы при любом завершении (успешном или с ошибкой)
trap pause_before_exit EXIT

# Функция для ожидания запуска шардов
wait_for_mongo() {
  local container=$1
  local port=$2
  echo "Ожидание запуска $container на порту $port..."
  until docker exec -i "$container" mongosh --quiet --port "$port" --eval "db.adminCommand('ping')" >/dev/null 2>&1; do
    sleep 2
  done
  echo "$container готов!"
}

# Функция для ожидания выбора PRIMARY
wait_for_primary() {
  local container=$1
  local port=$2
  echo "Ожидание статуса PRIMARY для $container (порт $port)..."
  until [ "$(docker exec -i "$container" mongosh --quiet --port "$port" --eval "rs.hello().isWritablePrimary" 2>/dev/null)" = "true" ]; do
    sleep 2
  done
  echo "$container стал PRIMARY!"
}

set -e

echo "1. Запуск и инициализация configSrv..."
docker compose up -d configSrv
wait_for_mongo configSrv 27017

docker exec configSrv mongosh --port 27017 --eval '
  rs.initiate({
    _id: "config_server",
    configsvr: true,
    members: [{ _id: 0, host: "configSrv:27017" }]
  })
'

echo "Ожидание выбора PRIMARY на configSrv..."
wait_for_primary configSrv 27017

echo "2. Запуск shard1 и shard2..."
docker compose up -d shard1 shard2
wait_for_mongo shard1 27018
wait_for_mongo shard2 27019

echo "3. Инициализация реплик shard1 и shard2..."
docker exec -i shard1 mongosh --port 27018 --eval '
  rs.initiate({
    _id: "shard1",
    members: [{ _id: 0, host: "shard1:27018" }]
  })
'

docker exec -i shard2 mongosh --port 27019 --eval '
  rs.initiate({
    _id: "shard2",
    members: [{ _id: 1, host: "shard2:27019" }]
  })
'

echo "Ожидание выбора PRIMARY на шардах..."
wait_for_primary shard1 27018
wait_for_primary shard2 27019

echo "4. Запуск mongos_router и pymongo_api..."
docker compose up -d
wait_for_mongo mongos_router 27020

echo "5. Настройка шардирования и загрузка данных..."
docker exec -i mongos_router mongosh --port 27020 --eval '
  sh.addShard("shard1/shard1:27018");
  sh.addShard("shard2/shard2:27019");
  sh.enableSharding("somedb");
  sh.shardCollection("somedb.helloDoc", { "name": "hashed" });
  const targetDb = db.getSiblingDB("somedb");
  const docs = Array.from({ length: 1000 }, (_, i) => ({ age: i, name: "ly" + i }));
  targetDb.helloDoc.insertMany(docs);
  print("Всего документов в роутере: " + targetDb.helloDoc.countDocuments());
'

echo "6. Проверка данных на шардах..."
echo -n "Документов на shard1: "
docker exec -i shard1 mongosh --quiet --port 27018 --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments()'

echo -n "Документов на shard2: "
docker exec -i shard2 mongosh --quiet --port 27019 --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments()'

echo "Готово!"
