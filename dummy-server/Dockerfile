# Every base image is pinned by tag and digest; Dependabot bumps both, and the
# Python tag is the source of truth for the repo's Python version (see
# scripts/sync-versions.sh).
FROM ghcr.io/astral-sh/uv:0.13.10@sha256:a3ea1357342c1a4bf9a0c53a3deb1b55379aefa037338d8113d5771efa01774f AS uv

FROM python:3.15-slim@sha256:08a4c22c92b79ec821a7ad49768480039ee5b7accac3955228e75366e30abc8e

# uv installs exactly what uv.lock lists, into the image's Python.
COPY --from=uv /uv /bin/uv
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
