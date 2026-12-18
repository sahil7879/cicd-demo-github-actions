FROM python:3.12.16-slim-bookworm
WORKDIR /app
COPY app.py release.json ./
USER 10001:10001
EXPOSE 8080
CMD ["python", "-B", "-u", "app.py"]
