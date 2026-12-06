FROM mariadb:11.8
RUN apt-get update && apt-get install -y --no-install-recommends mariadb-plugin-rocksdb \
 && rm -rf /var/lib/apt/lists/*
