FROM python:3.11.13-slim

RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg libsndfile1 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --extra-index-url https://download.pytorch.org/whl/cpu -r requirements.txt

COPY download.py model-sha256.json ./
RUN HF_HUB_DISABLE_TELEMETRY=1 DO_NOT_TRACK=1 python download.py /model && rm -rf /root/.cache

COPY server.py pipeline.py diarizer.py audio.py model-sha256.json NOTICE ./

RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin transcription
USER transcription

ENV HF_HUB_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1 DO_NOT_TRACK=1
ENV FERMION_CPU_THREADS=4 OMP_NUM_THREADS=4 MKL_NUM_THREADS=4 OPENBLAS_NUM_THREADS=4
EXPOSE 8080

CMD ["python", "server.py", "--model-dir", "/model", "--host", "0.0.0.0", "--port", "8080"]
