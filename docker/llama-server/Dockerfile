# Build stage
FROM nvidia/cuda:12.4.0-devel-ubuntu22.04 AS builder

# A llama.cpp release must know the model's architecture (the GGUF
# `general.architecture` key); an older build fails with
# "unknown model architecture". v1.1.1 (2026-12) loads qwen35 (Qwen3.5).
ARG LLAMA_CPP_VERSION=v1.1.1

RUN apt-get update && apt-get install -y \
    git cmake build-essential cuda-compat-12-4 libssl-dev \
    && rm -rf /var/lib/apt/lists/*

# cuda-compat provides libcuda.so.1 stub needed at link time.
# The real driver is mounted by nvidia-container-toolkit at runtime.
ENV LD_LIBRARY_PATH="/usr/local/cuda/compat:${LD_LIBRARY_PATH}"

RUN git clone --branch ${LLAMA_CPP_VERSION} --depth 1 \
    https://github.com/ggml-org/llama.cpp.git /build/llama.cpp

WORKDIR /build/llama.cpp
# LLAMA_OPENSSL gives llama-server its --ssl-* options. If CMake cannot find
# OpenSSL it only warns and builds a server without HTTPS, so the ldd check
# below fails the build instead.
RUN cmake -B build \
    -DGGML_CUDA=ON \
    -DLLAMA_OPENSSL=ON \
    -DGGML_NATIVE=OFF \
    -DCMAKE_BUILD_TYPE=Release \
    && cmake --build build --target llama-server -j$(nproc)

# Stage the binary and its shared libraries. The libraries are versioned
# (libllama.so -> libllama.so.1 -> libllama.so.1.x); cp -a keeps the links.
RUN ldd build/bin/llama-server | grep -q 'libssl\.so' \
    || { echo "llama-server was built without OpenSSL (no HTTPS)"; exit 1; } \
    && mkdir -p /out/bin /out/lib \
    && cp build/bin/llama-server /out/bin/ \
    && cp -a build/bin/lib*.so* /out/lib/

# Runtime stage
FROM nvidia/cuda:12.4.0-runtime-ubuntu22.04

RUN apt-get update && apt-get install -y \
    libgomp1 ca-certificates curl libssl3 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/bin/ /usr/local/bin/
COPY --from=builder /out/lib/ /usr/local/lib/

RUN ldconfig

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

VOLUME /models
VOLUME /certs

EXPOSE 8443

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
