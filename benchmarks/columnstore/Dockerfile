FROM mariadb:11.8
RUN apt-get update && apt-get install -y mariadb-plugin-columnstore procps \
 && rm -rf /var/lib/apt/lists/*
COPY columnstore-start.sh /usr/local/bin/columnstore-start.sh
RUN sed -i 's/\r$//' /usr/local/bin/columnstore-start.sh && chmod +x /usr/local/bin/columnstore-start.sh
ENTRYPOINT ["columnstore-start.sh"]
CMD ["mariadbd"]
