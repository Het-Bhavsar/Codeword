#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct MeshHandle MeshHandle;

MeshHandle *_Nullable mesh_open(const uint8_t *_Nullable key, size_t key_len,
                                const uint8_t *_Nullable files, size_t files_len,
                                const uint8_t *_Nullable name, size_t name_len, uint64_t now);
MeshHandle *_Nullable mesh_recover(const uint8_t *_Nullable key, size_t key_len,
                                   const uint8_t *_Nullable words, size_t words_len,
                                   const uint8_t *_Nullable file, size_t file_len, uint64_t now);
uint8_t *_Nonnull mesh_call(const MeshHandle *_Nonnull h, uint32_t op, uint64_t link, uint64_t now,
                            const uint8_t *_Nullable data, size_t len, size_t *_Nonnull out_len);
uint8_t *_Nonnull mesh_write_out(const uint8_t *_Nullable data, size_t len, size_t *_Nonnull out_len);
void mesh_free(uint8_t *_Nonnull p, size_t len);
void mesh_close(MeshHandle *_Nonnull h);
