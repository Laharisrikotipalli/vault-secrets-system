FROM python:3.12-slim AS builder

WORKDIR /build

COPY src/requirements.txt .
RUN pip install --no-cache-dir --target=/build/deps -r requirements.txt

FROM python:3.12-slim AS runtime

RUN useradd -u 1000 -m appuser

WORKDIR /app

COPY --from=builder /build/deps /usr/local/lib/python3.12/site-packages
COPY src/app.py .

USER appuser

CMD ["python", "app.py"]
