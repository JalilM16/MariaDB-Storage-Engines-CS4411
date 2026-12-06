FROM ubuntu:24.04
RUN apt-get update && apt-get install -y sysbench mariadb-client build-essential git \
    python3-venv python3-dev libmariadb-dev && rm -rf /var/lib/apt/lists/*
RUN git clone https://github.com/electrum/tpch-dbgen /opt/dbgen && make -C /opt/dbgen
RUN python3 -m venv /venv && /venv/bin/pip install mariadb pandas matplotlib
ENV PATH="/venv/bin:$PATH"
WORKDIR /bench
