FROM python:3.13-slim
WORKDIR /app
COPY server.py .
ENV MOCK_PORT=8088
EXPOSE 8088
CMD ["python3", "server.py"]
