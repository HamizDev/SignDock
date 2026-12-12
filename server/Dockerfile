FROM python:3.12-slim
WORKDIR /app
COPY relay.py /app/relay.py
RUN useradd --system --uid 10001 signdock && mkdir /data && chown signdock /data
USER signdock
ENV SIGNDOCK_BIND=0.0.0.0
EXPOSE 8080
CMD ["python", "-u", "relay.py"]
