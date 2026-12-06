# MariaDB 11.8 (same version as Jalil's benchmarks) + the MyRocks plugin.
FROM mariadb:11.8
RUN apt-get update \
 && apt-get install -y --no-install-recommends mariadb-plugin-rocksdb \
 && rm -rf /var/lib/apt/lists/*
COPY my.cnf /etc/mysql/conf.d/zz-fin.cnf
