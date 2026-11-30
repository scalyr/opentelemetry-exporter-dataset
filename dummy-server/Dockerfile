FROM python:3.11-slim-bullseye

# uv, pinned; installs exactly what uv.lock lists, into the image's Python.
COPY --from=ghcr.io/astral-sh/uv:0.13.10 /uv /bin/uv
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    PATH="/code/.venv/bin:$PATH"

# Copy only the lock first so the dependency layer is cached.
WORKDIR /code
COPY pyproject.toml uv.lock .python-version /code/
RUN uv sync --frozen --no-dev

COPY . /code

# https://www.uvicorn.org/settings/
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--reload", "--workers", "20"]
