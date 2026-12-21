#!/bin/bash

# Замер времени выполнения скрипта
SECONDS=0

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
  echo "Ожидание выбора PRIMARY в реплике через $container (порт $port)..."
  until [ -n "$(docker exec "$container" mongosh --quiet --port "$port" --eval "rs.hello().primary || ''" 2>/dev/null | tr -d '\r')" ]; do
    sleep 2
  done
  local primary_host
  primary_host=$(docker exec "$container" mongosh --quiet --port "$port" --eval "rs.hello().primary" 2>/dev/null | tr -d '\r')
  echo "PRIMARY выбран: $primary_host"
}

# Функция для ожидания готовности Redis
wait_for_redis() {
  local container=$1
  local port=$2
  echo "Ожидание ответа от $container (порт $port)..."
  until [ "$(docker exec "$container" redis-cli -p "$port" ping 2>/dev/null | tr -d '\r')" = "PONG" ]; do
    sleep 1
  done
  echo "$container готов!"
}

set -e

echo "1. Запуск и инициализация configSrv (3 реплики)..."
docker compose up -d configSrv1 configSrv2 configSrv3
wait_for_mongo configSrv1 27017
wait_for_mongo configSrv2 27025
wait_for_mongo configSrv3 27026

docker exec configSrv1 mongosh --port 27017 --eval '
  try {
    rs.status();
    print("config_server уже инициализирован");
  } catch (e) {
    rs.initiate({
      _id: "config_server",
      configsvr: true,
      members: [
        { _id: 0, host: "configSrv1:27017" },
        { _id: 1, host: "configSrv2:27025" },
        { _id: 2, host: "configSrv3:27026" }
      ]
    });
  }
'
wait_for_primary configSrv1 27017

echo "2. Запуск всех 6 реплик шардов..."
docker compose up -d shard1_1 shard1_2 shard1_3 shard2_1 shard2_2 shard2_3
wait_for_mongo shard1_1 27018
wait_for_mongo shard1_2 27021
wait_for_mongo shard1_3 27022
wait_for_mongo shard2_1 27019
wait_for_mongo shard2_2 27023
wait_for_mongo shard2_3 27024

echo "3. Инициализация реплик shard1 и shard2 (по 3 узла)..."
docker exec shard1_1 mongosh --port 27018 --eval '
  try {
    rs.status();
    print("shard1 уже инициализирован");
  } catch (e) {
    rs.initiate({
      _id: "shard1",
      members: [
        { _id: 0, host: "shard1_1:27018" },
        { _id: 1, host: "shard1_2:27021" },
        { _id: 2, host: "shard1_3:27022" }
      ]
    });
  }
'

docker exec shard2_1 mongosh --port 27019 --eval '
  try {
    rs.status();
    print("shard2 уже инициализирован");
  } catch (e) {
    rs.initiate({
      _id: "shard2",
      members: [
        { _id: 0, host: "shard2_1:27019" },
        { _id: 1, host: "shard2_2:27023" },
        { _id: 2, host: "shard2_3:27024" }
      ]
    });
  }
'

echo "Ожидание выбора PRIMARY на шардах..."
wait_for_primary shard1_1 27018
wait_for_primary shard2_1 27019

echo "4. Запуск mongos_router и redis..."
docker compose up mongos_router redis_1 redis_2 redis_3 redis_4 redis_5 redis_6 -d
wait_for_mongo mongos_router 27020

echo "5. Инициализация Redis Cluster (3 шарда по 2 узла: 3 мастера + 3 реплики)..."
REDIS_STATE=$(docker exec redis_1 redis-cli -p 7001 cluster info 2>/dev/null | grep "cluster_state:ok" | tr -d '\r' || true)

if [ -z "$REDIS_STATE" ]; then
  REDIS_NODES=""
  for i in 1 2 3 4 5 6; do
    IP=$(docker exec "redis_$i" hostname -i | awk '{print $1}' | tr -d '\r')
    REDIS_NODES="$REDIS_NODES $IP:700$i"
  done

  echo "Создание кластера на узлах:$REDIS_NODES"
  docker exec -i redis_1 redis-cli --cluster create $REDIS_NODES --cluster-replicas 1 --cluster-yes
else
  echo "Redis Cluster уже инициализирован."
fi

echo "6. Настройка шардирования и загрузка данных..."
docker exec -i mongos_router mongosh --port 27020 --eval '
  const shards = db.adminCommand({ listShards: 1 }).shards.map(s => s._id);
  if (!shards.includes("shard1")) {
    sh.addShard("shard1/shard1_1:27018,shard1_2:27021,shard1_3:27022");
  }
  if (!shards.includes("shard2")) {
    sh.addShard("shard2/shard2_1:27019,shard2_2:27023,shard2_3:27024");
  }

  sh.enableSharding("somedb");
  sh.shardCollection("somedb.helloDoc", { "name": "hashed" });

  const targetDb = db.getSiblingDB("somedb");
  if (targetDb.helloDoc.countDocuments() === 0) {
    const docs = Array.from({ length: 1000 }, (_, i) => ({ age: i, name: "ly" + i }));
    targetDb.helloDoc.insertMany(docs);
  }
  print("Всего документов в роутере: " + targetDb.helloDoc.countDocuments());
'

echo "7. Итоговая проверка кластеров..."
echo -n "Документов на MongoDB shard1: "
docker exec shard1_1 mongosh --quiet --port 27018 --eval 'db.getMongo().setReadPref("primaryPreferred"); db.getSiblingDB("somedb").helloDoc.countDocuments()'

echo -n "Документов на MongoDB shard2: "
docker exec shard2_1 mongosh --quiet --port 27019 --eval 'db.getMongo().setReadPref("primaryPreferred"); db.getSiblingDB("somedb").helloDoc.countDocuments()'

echo "Статус Redis Cluster:"
docker exec redis_1 redis-cli -p 7001 cluster info | grep -E "cluster_state|cluster_slots_assigned|cluster_known_nodes|cluster_size"

echo "8. Запуск pymongo_api (версии приложения, которая работает с Redis cluster)..."
docker compose up pymongo_api_redis_cluster -d

echo ""
echo "=== Статистика запуска ==="
echo "Общее время выполнения: $((SECONDS / 60)) мин $((SECONDS % 60)) сек"
echo ""
echo "Потребление ресурсов контейнерами:"
docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}"
echo ""
docker stats --no-stream --format "{{.CPUPerc}} {{.MemUsage}}" | awk '
{
  gsub(/%/, "", $1);
  cpu += $1;

  val = $2;
  if (val ~ /GiB/) { sub(/GiB/, "", val); mem += val * 1024; }
  else if (val ~ /MiB/) { sub(/MiB/, "", val); mem += val; }
  else if (val ~ /KiB/) { sub(/KiB/, "", val); mem += val / 1024; }
}
END {
  printf "ИТОГО по всем контейнерам: CPU = %.2f%% | RAM = %.1f MiB (%.2f GiB)\n", cpu, mem, mem/1024
}'

echo "Готово! Кластер Mongo (3 configSrv + 2x3 shards + mongos) + Кластер Redis (3x2 shards) + API запущены."
