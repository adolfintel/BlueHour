/* nvlegacy D3DX10 compatibility shim for Cascades.
 *
 * Cascades.exe imports d3dx10.dll and calls the March 2007 D3DX10 entry points
 * D3DX10CompileShaderFromFileA and D3DX10PreprocessShaderFromFileA.  Wine's
 * d3dx10_43.dll implements the final D3DX10 names, not those early names, and
 * its SaveTexture and some D3DX helpers are stubs.  This shim exports exactly
 * the imports made by Cascades, forwards the final names to d3dx10_43.dll, and
 * implements the missing shader compile/preprocess paths through d3dcompiler.
 */

#include <windows.h>
#include <string.h>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <direct.h>

#ifdef NV_DEBUG_COMPILE_ARGS
#endif

typedef void *blob_t;

typedef HRESULT (WINAPI *d3dcompile_t)(const void *src, SIZE_T size, const char *name,
                                       const void *defines, const void *include,
                                       const char *entry, const char *target,
                                       UINT flags1, UINT flags2, blob_t *code, blob_t *error);

typedef HRESULT (WINAPI *d3dcompilefromfile_t)(const char *file, const void *defines,
                                               const void *include, const char *entry,
                                               const char *target, UINT flags1, UINT flags2,
                                               blob_t *code, blob_t *error);

typedef HRESULT (WINAPI *d3dpreprocess_t)(const void *src, SIZE_T size, const char *name,
                                          const void *defines, const void *include,
                                          blob_t *code, blob_t *error);

typedef HRESULT (WINAPI *d3dcreateblob_t)(SIZE_T size, blob_t *blob);

typedef HRESULT (WINAPI *create_font_a_t)(void *device, int height, unsigned width,
                                          unsigned weight, unsigned mip_levels, int italic,
                                          unsigned charset, unsigned output_precision,
                                          unsigned quality, unsigned pitch_family,
                                          const char *face_name, void **font);

typedef HRESULT (WINAPI *create_sprite_t)(void *device, unsigned flags, void **sprite);

typedef HRESULT (WINAPI *save_file_a_t)(void *device, void *resource, const char *file);

typedef HRESULT (WINAPI *save_memory_t)(void *device, void *resource, blob_t *code,
                                        unsigned format);

typedef void *(WINAPI *matrix_float_t)(void *out, float angle);

typedef void *(WINAPI *matrix_scale_t)(void *out, float x, float y, float z);

typedef void *(WINAPI *matrix_two_t)(void *out, const void *a, const void *b);

typedef void *(WINAPI *vec3_transform_coord_t)(void *out, const void *v, const void *m);

static HMODULE d3dx10_43_module;
static HMODULE d3dcompiler_module;
static char d3dx10_module_dir[MAX_PATH];
static char d3dx10_current_dir[MAX_PATH];

static HRESULT read_file_one(const char *name, void **data, SIZE_T *size);
static HRESULT read_file_alloc(const char *name, void **data, SIZE_T *size);
static HRESULT call_d3dcreate_blob(SIZE_T size, blob_t *blob);

static BOOL nv_d3dx10_verbose(void)
{
    static int cached = -1;
    const char *v = getenv("NV_D3DX10_TRACE");

    if (cached < 0)
        cached = v && *v && strcmp(v, "0") && strcmp(v, "off") && strcmp(v, "none") && strcmp(v, "false");
    return cached;
}

#define NV_D3DX10_LOG(...) do { if (nv_d3dx10_verbose()) fprintf(__VA_ARGS__); } while (0)

static void d3dx10_append_log(const char *log_name, const char *header, const void *data, SIZE_T size)
{
    char path[MAX_PATH];
    FILE *fp;

    if (!nv_d3dx10_verbose() || !data || !size)
        return;

    if (d3dx10_module_dir[0])
        snprintf(path, sizeof(path), "%s\\%s", d3dx10_module_dir, log_name);
    else
        snprintf(path, sizeof(path), "%s", log_name);

    fp = fopen(path, "a");
    if (!fp)
        return;

    if (header)
        fputs(header, fp);
    fwrite(data, 1, size, fp);
    fclose(fp);
}

static void d3dx10_write_cso(int call, const void *data, SIZE_T size)
{
    char path[MAX_PATH];
    FILE *fp;

    if (!nv_d3dx10_verbose() || !data || !size)
        return;

    if (d3dx10_module_dir[0])
        snprintf(path, sizeof(path), "%s\\nv_d3dx10_shader_%03d.cso", d3dx10_module_dir, call);
    else
        snprintf(path, sizeof(path), "nv_d3dx10_shader_%03d.cso", call);

    fp = fopen(path, "wb");
    if (!fp)
        return;

    fwrite(data, 1, size, fp);
    fclose(fp);
}

static BOOL nv_d3dx10_cache_enabled(void)
{
    static int cached = -1;
    const char *v = getenv("NV_D3DX10_NO_CACHE");

    if (cached < 0)
        cached = !(v && *v && strcmp(v, "0") && strcmp(v, "off") && strcmp(v, "false"));
    return cached;
}

static unsigned long long d3dx10_hash_update(unsigned long long h, const void *data, SIZE_T size)
{
    const unsigned char *p = (const unsigned char *)data;
    SIZE_T i;

    h ^= (unsigned long long)size;
    for (i = 0; i < 8 && i < sizeof(size); i++)
        h = (h ^ ((unsigned long long)size & (0xffull << (i * 8)))) * 1099511628211ull;

    for (i = 0; i < size; i++)
        h = (h ^ p[i]) * 1099511628211ull;
    return h;
}

static unsigned long long d3dx10_hash_string(unsigned long long h, const char *s)
{
    h ^= 0x535452ull;
    if (!s)
        return (h ^ 0) * 1099511628211ull;
    while (*s)
        h = (h ^ (unsigned char)*s++) * 1099511628211ull;
    h = h * 1099511628211ull;
    return h;
}

static unsigned long long d3dx10_compile_key(const void *src, SIZE_T size, const char *file,
                                             const char *entry, const char *target,
                                             UINT flags1, UINT flags2)
{
    static const char *cache_version = "nv_d3dx10_shader_cache_v1";
    unsigned long long h = 14695981039346656037ull;

    h = d3dx10_hash_string(h, cache_version);
    h = d3dx10_hash_string(h, target);
    h = d3dx10_hash_string(h, entry);
    h = d3dx10_hash_string(h, file);
    h = d3dx10_hash_update(h, src, size);
    h = d3dx10_hash_update(h, &flags1, sizeof(flags1));
    h = d3dx10_hash_update(h, &flags2, sizeof(flags2));
    if (!h)
        h = 0x9e3779b97f4a7c15ull;
    return h;
}

static void d3dx10_cache_dir(char *out)
{
    if (d3dx10_module_dir[0])
        snprintf(out, MAX_PATH, "%s\\nv_d3dx10_cache", d3dx10_module_dir);
    else
        snprintf(out, MAX_PATH, "nv_d3dx10_cache");

    _mkdir(out);
}

static void d3dx10_cache_path(unsigned long long key, char *out)
{
    char dir[MAX_PATH];

    d3dx10_cache_dir(dir);
    snprintf(out, MAX_PATH, "%s\\%016llx.dxbc", dir, key);
}

typedef struct {
    char magic[8];
    unsigned long size;
    unsigned long reserved;
} d3dx10_cache_header;

static const void *d3dx10_blob_bytes(void *obj, SIZE_T *size)
{
    void **vtable;
    const void *(WINAPI *get_pointer)(void *);
    SIZE_T (WINAPI *get_size)(void *);

    if (!obj || !size)
        return NULL;

    vtable = *(void ***)obj;
    if (!vtable)
        return NULL;

    get_pointer = (const void *(WINAPI *)(void *))vtable[3];
    get_size = (SIZE_T (WINAPI *)(void *))vtable[4];
    *size = get_size(obj);
    return get_pointer(obj);
}

static BOOL d3dx10_cache_load(unsigned long long key, blob_t *code)
{
    char path[MAX_PATH];
    d3dx10_cache_header header;
    void *new_blob = NULL;
    void **vtable;
    void *(WINAPI *get_pointer)(void *);
    SIZE_T (WINAPI *get_size)(void *);
    void (WINAPI *release)(void *);
    void *dst;
    FILE *fp;

    if (!code || !nv_d3dx10_cache_enabled())
        return FALSE;

    d3dx10_cache_path(key, path);
    fp = fopen(path, "rb");
    if (!fp)
        return FALSE;

    if (fread(&header, sizeof(header), 1, fp) != 1 ||
        memcmp(header.magic, "NV10CACH", 8) != 0 ||
        header.size == 0 || header.size > 16u * 1024u * 1024u)
    {
        fclose(fp);
        return FALSE;
    }

    if (FAILED(call_d3dcreate_blob((SIZE_T)header.size, &new_blob)) || !new_blob) {
        fclose(fp);
        return FALSE;
    }

    vtable = *(void ***)new_blob;
    get_pointer = (void *(WINAPI *)(void *))vtable[3];
    get_size = (SIZE_T (WINAPI *)(void *))vtable[4];
    release = (void (WINAPI *)(void *))vtable[2];
    (void)get_size;

    dst = get_pointer(new_blob);
    if (!dst || fread(dst, 1, header.size, fp) != header.size) {
        if (release)
            release(new_blob);
        fclose(fp);
        return FALSE;
    }

    fclose(fp);
    *code = new_blob;
    return TRUE;
}

static void d3dx10_cache_store(unsigned long long key, blob_t *code)
{
    char path[MAX_PATH];
    d3dx10_cache_header header;
    void *obj;
    const void *bytes;
    SIZE_T size = 0;
    FILE *fp;

    if (!key || !code || !*code || !nv_d3dx10_cache_enabled())
        return;

    obj = *code;
    bytes = d3dx10_blob_bytes(obj, &size);
    if (!bytes || size == 0 || size > 16u * 1024u * 1024u)
        return;

    memset(&header, 0, sizeof(header));
    memcpy(header.magic, "NV10CACH", 8);
    header.size = (unsigned long)size;

    d3dx10_cache_path(key, path);
    fp = fopen(path, "wb");
    if (!fp)
        return;

    fwrite(&header, sizeof(header), 1, fp);
    fwrite(bytes, 1, size, fp);
    fclose(fp);
}

static HRESULT read_file_one(const char *name, void **data, SIZE_T *size);
static HRESULT read_file_alloc(const char *name, void **data, SIZE_T *size);

static void set_current_dir_from_file(const char *file)
{
    char copy[MAX_PATH];
    char *last;

    d3dx10_current_dir[0] = 0;
    if (!file)
        return;

    snprintf(copy, sizeof(copy), "%s", file);
    last = strrchr(copy, '\\');
    if (!last)
        last = strrchr(copy, '/');
    if (last)
    {
        *last = 0;
        GetFullPathNameA(copy, sizeof(d3dx10_current_dir), d3dx10_current_dir, NULL);
    }
}

static const GUID g_iid_iunknown =
    {0x00000000, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const GUID g_iid_id3dinclude =
    {0x885f80f8, 0x519f, 0x4218, {0xA7, 0x0B, 0x95, 0x11, 0x04, 0x0B, 0x3F, 0x2A}};

static HRESULT WINAPI include_query(void *self, const void *riid, void **out)
{
    const GUID *id = (const GUID *)riid;

    if (!out)
        return E_POINTER;
    if (!id)
    {
        NV_D3DX10_LOG(stderr, "nv-d3dx10: include QueryInterface null IID\n");
        return E_POINTER;
    }
    if (IsEqualGUID(id, &g_iid_iunknown) || IsEqualGUID(id, &g_iid_id3dinclude))
    {
        NV_D3DX10_LOG(stderr, "nv-d3dx10: include QueryInterface accepted\n");
        *out = self;
        return S_OK;
    }

    NV_D3DX10_LOG(stderr, "nv-d3dx10: include QueryInterface rejected {%08lx-%04x-%04x}\n",
            (unsigned long)id->Data1, id->Data2, id->Data3);
    *out = NULL;
    return E_NOINTERFACE;
}

static ULONG WINAPI include_addref(void *self)
{
    (void)self;
    NV_D3DX10_LOG(stderr, "nv-d3dx10: include AddRef\n");
    return 1;
}

static ULONG WINAPI include_release(void *self)
{
    (void)self;
    return 1;
}

static HRESULT WINAPI include_open(void *self, int type, const char *name,
                                   const void *parent_data, const void **data,
                                   unsigned int *bytes)
{
    char candidates[4][MAX_PATH];
    int n = 0, i;

    (void)self;
    (void)type;

    if (!name || !data || !bytes)
        return E_INVALIDARG;

    NV_D3DX10_LOG(stderr, "nv-d3dx10: include Open %s parent=%s\n", name,
            (parent_data && *(const char *)parent_data) ? (const char *)parent_data : "(none)");

    if (parent_data && *(const char *)parent_data)
    {
        char parent_dir[MAX_PATH];
        char *last;
        snprintf(parent_dir, sizeof(parent_dir), "%s", (const char *)parent_data);
        last = strrchr(parent_dir, '\\');
        if (!last)
            last = strrchr(parent_dir, '/');
        if (last)
        {
            *last = 0;
            snprintf(candidates[n++], MAX_PATH, "%s\\%s", parent_dir, name);
        }
    }

    if (d3dx10_current_dir[0])
        snprintf(candidates[n++], MAX_PATH, "%s\\%s", d3dx10_current_dir, name);
    if (d3dx10_module_dir[0])
        snprintf(candidates[n++], MAX_PATH, "%s\\..\\shaders\\%s", d3dx10_module_dir, name);
    snprintf(candidates[n++], MAX_PATH, "%s", name);

    for (i = 0; i < n; i++)
    {
        void *buffer = NULL;
        SIZE_T size = 0;

        if (SUCCEEDED(read_file_one(candidates[i], &buffer, &size)))
        {
            *data = buffer;
            *bytes = (unsigned int)size;
            return S_OK;
        }
    }

    return HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
}

static HRESULT WINAPI include_close(void *self, const void *data)
{
    (void)self;
    if (data)
        HeapFree(GetProcessHeap(), 0, (void *)data);
    return S_OK;
}

static void *d3dx10_include_vtable[] =
{
    (void *)include_query,
    (void *)include_addref,
    (void *)include_release,
    (void *)include_open,
    (void *)include_close
};

static void *d3dx10_include = d3dx10_include_vtable;

static BOOL file_exists_a(const char *path)
{
    DWORD attrs;
    if (!path)
        return FALSE;
    attrs = GetFileAttributesA(path);
    return attrs != INVALID_FILE_ATTRIBUTES && !(attrs & FILE_ATTRIBUTE_DIRECTORY);
}

static BOOL resolve_include_path(const char *current_file, const char *name, char *out, SIZE_T cap)
{
    char dir[MAX_PATH];
    char *last;
    int i = 0;

    if (!current_file || !name || !out)
        return FALSE;

    snprintf(dir, sizeof(dir), "%s", current_file);
    last = strrchr(dir, '\\');
    if (!last)
        last = strrchr(dir, '/');
    if (last)
        *last = 0;

    if (dir[0] && snprintf(out, cap, "%s\\%s", dir, name) > 0 && file_exists_a(out))
        return TRUE;

    if (d3dx10_module_dir[0])
    {
        snprintf(out, cap, "%s\\..\\shaders\\%s", d3dx10_module_dir, name);
        if (file_exists_a(out))
            return TRUE;

        snprintf(out, cap, "%s\\%s", d3dx10_module_dir, name);
        if (file_exists_a(out))
            return TRUE;
    }

    snprintf(out, cap, "%s", name);
    if (file_exists_a(out))
        return TRUE;

    (void)i;
    return FALSE;
}

static HRESULT append_bytes(char **buf, SIZE_T *len, SIZE_T *cap, const void *data, SIZE_T n)
{
    if (!data || !n)
        return S_OK;
    if (*len + n + 1 > *cap)
    {
        SIZE_T next = *cap ? *cap : 4096;
        char *grown;
        while (next < *len + n + 1)
            next *= 2;
        grown = (*cap == 0)
                    ? HeapAlloc(GetProcessHeap(), 0, next)
                    : HeapReAlloc(GetProcessHeap(), 0, *buf, next);
        if (!grown)
        {
            NV_D3DX10_LOG(stderr, "nv-d3dx10: append realloc failed len=%u n=%u cap=%u\n",
                    (unsigned)*len, (unsigned)n, (unsigned)*cap);
            return E_OUTOFMEMORY;
        }
        *buf = grown;
        *cap = next;
    }
    memcpy(*buf + *len, data, n);
    *len += n;
    (*buf)[*len] = 0;
    return S_OK;
}

static BOOL d3dx10_ident_char(char c)
{
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') || c == '_';
}

static BOOL d3dx10_ident_start(char c)
{
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

static BOOL d3dx10_space_char(char c)
{
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

static SIZE_T d3dx10_skip_comment(const char *text, SIZE_T pos)
{
    if (text[pos] == '/' && text[pos + 1] == '/')
    {
        pos += 2;
        while (pos < SIZE_MAX && text[pos] != '\n')
            pos++;
    }
    else if (text[pos] == '/' && text[pos + 1] == '*')
    {
        pos += 2;
        while (pos < SIZE_MAX && !(text[pos] == '*' && text[pos + 1] == '/'))
            pos++;
        if (pos < SIZE_MAX)
            pos += 2;
    }
    return pos;
}

static SIZE_T d3dx10_next_token(const char *text, SIZE_T len, SIZE_T pos)
{
    while (pos < len)
    {
        if (d3dx10_space_char(text[pos]))
        {
            pos++;
            continue;
        }
        if (pos + 1 < len && text[pos] == '/' && (text[pos + 1] == '/' || text[pos + 1] == '*'))
        {
            pos = d3dx10_skip_comment(text, pos);
            continue;
        }
        break;
    }
    return pos;
}

static SIZE_T d3dx10_line_comment_end(const char *text, SIZE_T pos)
{
    while (pos < SIZE_MAX && text[pos] != '\n')
        pos++;
    return pos;
}

static SIZE_T d3dx10_block_comment_end(const char *text, SIZE_T pos)
{
    pos += 2;
    while (pos + 1 < SIZE_MAX && !(text[pos] == '*' && text[pos + 1] == '/'))
        pos++;
    if (pos + 1 < SIZE_MAX)
        return pos + 2;
    return pos;
}

static SIZE_T d3dx10_struct_open(const char *text, SIZE_T len, SIZE_T after_struct)
{
    SIZE_T p = d3dx10_next_token(text, len, after_struct);

    while (p < len && text[p] != '{' && text[p] != ';')
    {
        if (p + 1 < len && text[p] == '/' && (text[p + 1] == '/' || text[p + 1] == '*'))
        {
            p = d3dx10_skip_comment(text, p);
            continue;
        }
        p++;
    }
    return p < len && text[p] == '{' ? p : SIZE_MAX;
}

static SIZE_T d3dx10_block_end(const char *text, SIZE_T len, SIZE_T open)
{
    int depth = 0;
    SIZE_T p = open;

    while (p < len)
    {
        if (p + 1 < len && text[p] == '/' && (text[p + 1] == '/' || text[p + 1] == '*'))
        {
            p = d3dx10_skip_comment(text, p);
            continue;
        }
        if (text[p] == '{')
        {
            depth++;
        }
        else if (text[p] == '}')
        {
            depth--;
            if (depth == 0)
                return p;
        }
        p++;
    }
    return SIZE_MAX;
}

static BOOL d3dx10_parse_semantic(const char *text, SIZE_T len, SIZE_T after,
                                  SIZE_T *base, SIZE_T *base_len, SIZE_T *digits,
                                  SIZE_T *digits_len, SIZE_T *end)
{
    SIZE_T p = d3dx10_next_token(text, len, after);
    SIZE_T tok_start = p;
    SIZE_T base_end;
    SIZE_T digit_end;

    *base = 0;
    *base_len = 0;
    *digits = 0;
    *digits_len = 0;
    *end = tok_start;

    if (p >= len || !d3dx10_ident_start(text[p]))
        return FALSE;

    while (p < len && d3dx10_ident_char(text[p]))
        p++;

    base_end = tok_start;
    while (base_end < p && ((text[base_end] >= 'A' && text[base_end] <= 'Z') ||
                            (text[base_end] >= 'a' && text[base_end] <= 'z') ||
                            text[base_end] == '_'))
        base_end++;

    digit_end = base_end;
    while (digit_end < p && text[digit_end] >= '0' && text[digit_end] <= '9')
        digit_end++;

    if (digit_end != p)
        return FALSE;

    *base = tok_start;
    *base_len = base_end - tok_start;
    *digits = base_end;
    *digits_len = digit_end - base_end;
    *end = digit_end;
    return TRUE;
}

static BOOL d3dx10_semantic_name_is(const char *text, SIZE_T pos, SIZE_T len, const char *name)
{
    SIZE_T n = strlen(name);
    return len == n && memcmp(text + pos, name, n) == 0;
}

static SIZE_T d3dx10_semantic_index(const char *text, SIZE_T pos, SIZE_T len)
{
    SIZE_T value = 0;
    SIZE_T i;

    for (i = 0; i < len; i++)
        value = value * 10 + (SIZE_T)(text[pos + i] - '0');
    return value;
}

static void d3dx10_scan_struct_explicit_semantics(const char *text, SIZE_T len,
                                                   SIZE_T start, SIZE_T end,
                                                   unsigned char *tex, unsigned char *col)
{
    SIZE_T pos = start;

    while (pos < end)
    {
        if (pos + 1 < len && text[pos] == '/' && (text[pos + 1] == '/' || text[pos + 1] == '*'))
        {
            pos = d3dx10_skip_comment(text, pos);
            continue;
        }

        if (text[pos] == ':')
        {
            SIZE_T base, base_len, digits, digits_len, sem_end;

            if (d3dx10_parse_semantic(text, len, pos + 1, &base, &base_len, &digits,
                                      &digits_len, &sem_end) && sem_end <= end && digits_len)
            {
                SIZE_T idx = d3dx10_semantic_index(text, digits, digits_len);

                if (idx < 256)
                {
                    if (d3dx10_semantic_name_is(text, base, base_len, "TEXCOORD"))
                        tex[idx] = 1;
                    else if (d3dx10_semantic_name_is(text, base, base_len, "COLOR"))
                        col[idx] = 1;
                }
                pos = sem_end;
                continue;
            }
        }

        pos++;
    }
}

static SIZE_T d3dx10_alloc_semantic_index(unsigned char *used)
{
    SIZE_T i;

    for (i = 0; i < 256; i++)
    {
        if (!used[i])
        {
            used[i] = 1;
            return i;
        }
    }
    return 0;
}

static void *replace_legacy_semantics(const void *source, SIZE_T len, const char *target,
                                      BOOL layout_mode, SIZE_T *out_len)
{
    const char *text = (const char *)source;
    char *out = NULL;
    char replacement[32];
    char struct_name[64];
    SIZE_T cap = 0, out_size = 0;
    SIZE_T pos = 0;
    SIZE_T block_close = SIZE_MAX;
    unsigned char tex_global[256];
    unsigned char col_global[256];
    unsigned char tex_block[256];
    unsigned char col_block[256];
    unsigned char *tex_used = tex_global;
    unsigned char *col_used = col_global;
    BOOL pixel = target && target[0] == 'p' && target[1] == 's' && target[2] == '_';

    struct_name[0] = 0;
    memset(tex_global, 0, sizeof(tex_global));
    memset(col_global, 0, sizeof(col_global));
    memset(tex_block, 0, sizeof(tex_block));
    memset(col_block, 0, sizeof(col_block));

    while (pos < len)
    {
        if (pos + 1 < len && text[pos] == '/' && text[pos + 1] == '/')
        {
            SIZE_T end = d3dx10_line_comment_end(text, pos);
            append_bytes(&out, &out_size, &cap, text + pos, end - pos);
            pos = end;
            continue;
        }

        if (pos + 1 < len && text[pos] == '/' && text[pos + 1] == '*')
        {
            SIZE_T end = d3dx10_block_comment_end(text, pos);
            append_bytes(&out, &out_size, &cap, text + pos, end - pos);
            pos = end;
            continue;
        }

        if (block_close != SIZE_MAX && pos >= block_close)
        {
            block_close = SIZE_MAX;
            struct_name[0] = 0;
            tex_used = tex_global;
            col_used = col_global;
            memset(tex_block, 0, sizeof(tex_block));
            memset(col_block, 0, sizeof(col_block));
        }

        if (pos + 7 <= len && memcmp(text + pos, "struct ", 7) == 0)
        {
            SIZE_T name_pos = d3dx10_next_token(text, len, pos + 7);
            SIZE_T name_end = name_pos;
            SIZE_T open;

            while (name_end < len && d3dx10_ident_char(text[name_end]))
                name_end++;
            if (name_end > name_pos && name_end - name_pos < sizeof(struct_name))
            {
                memcpy(struct_name, text + name_pos, name_end - name_pos);
                struct_name[name_end - name_pos] = 0;
            }

            open = d3dx10_struct_open(text, len, name_end);
            if (open != SIZE_MAX)
            {
                block_close = d3dx10_block_end(text, len, open);
                if (block_close != SIZE_MAX)
                {
                    tex_used = tex_block;
                    col_used = col_block;
                    memset(tex_block, 0, sizeof(tex_block));
                    memset(col_block, 0, sizeof(col_block));
                    d3dx10_scan_struct_explicit_semantics(text, len, open + 1, block_close,
                                                          tex_block, col_block);
                }
            }
        }

        if (text[pos] == ':')
        {
            SIZE_T base, base_len, digits, digits_len, tok_end;

            if (d3dx10_parse_semantic(text, len, pos + 1, &base, &base_len, &digits,
                                      &digits_len, &tok_end))
            {
                SIZE_T after = d3dx10_next_token(text, len, tok_end);
                BOOL is_return_semantic = after < len && text[after] == '{';
                BOOL is_texcoord = d3dx10_semantic_name_is(text, base, base_len, "TEXCOORD");
                BOOL is_color = d3dx10_semantic_name_is(text, base, base_len, "COLOR");

                if (digits_len && is_texcoord)
                {
                    SIZE_T idx = d3dx10_semantic_index(text, digits, digits_len);
                    if (idx < 256)
                        tex_used[idx] = 1;
                    append_bytes(&out, &out_size, &cap, text + pos, tok_end - pos);
                    pos = tok_end;
                    continue;
                }

                if (digits_len && is_color)
                {
                    SIZE_T idx = d3dx10_semantic_index(text, digits, digits_len);
                    if (idx < 256)
                        col_used[idx] = 1;
                    append_bytes(&out, &out_size, &cap, text + pos, tok_end - pos);
                    pos = tok_end;
                    continue;
                }

                if (base_len == 8 && memcmp(text + base, "POSITION", 8) == 0)
                {
                    if (!layout_mode &&
                        (strncmp(struct_name, "v2f", 3) == 0 || strncmp(struct_name, "g2f", 3) == 0) &&
                        strncmp(target, "gs_", 3) != 0)
                    {
                        append_bytes(&out, &out_size, &cap, text + pos, 0);
                        append_bytes(&out, &out_size, &cap, ": SV_Position", 13);
                        pos = tok_end;
                        continue;
                    }
                    append_bytes(&out, &out_size, &cap, text + pos, tok_end - pos);
                    pos = tok_end;
                    continue;
                }

                if (!digits_len && is_color)
                {
                    int n;

                    if (pixel && is_return_semantic)
                    {
                        append_bytes(&out, &out_size, &cap, text + pos, 0);
                        append_bytes(&out, &out_size, &cap, ": SV_Target", 11);
                        pos = tok_end;
                        continue;
                    }

                    if (is_return_semantic)
                    {
                        append_bytes(&out, &out_size, &cap, text + pos, 0);
                        n = snprintf(replacement, sizeof(replacement), ": COLOR0");
                        append_bytes(&out, &out_size, &cap, replacement, n > 0 ? n : 0);
                        pos = tok_end;
                        continue;
                    }

                    {
                        SIZE_T idx = d3dx10_alloc_semantic_index(col_used);
                        int n2;

                        append_bytes(&out, &out_size, &cap, text + pos, 0);
                        n2 = snprintf(replacement, sizeof(replacement), ": COLOR%u", (unsigned)idx);
                        append_bytes(&out, &out_size, &cap, replacement, n2 > 0 ? n2 : 0);
                        pos = tok_end;
                        continue;
                    }
                }

                if (!digits_len && is_texcoord)
                {
                    SIZE_T idx = is_return_semantic ? 0 : d3dx10_alloc_semantic_index(tex_used);
                    int n;

                    append_bytes(&out, &out_size, &cap, text + pos, 0);
                    n = snprintf(replacement, sizeof(replacement), ": TEXCOORD%u", (unsigned)idx);
                    append_bytes(&out, &out_size, &cap, replacement, n > 0 ? n : 0);
                    pos = tok_end;
                    continue;
                }

                append_bytes(&out, &out_size, &cap, text + pos, tok_end - pos);
                pos = tok_end;
                continue;
            }
        }

        append_bytes(&out, &out_size, &cap, text + pos, 1);
        pos++;
    }

    *out_len = out_size;
    return out;
}

#define D3DX10_MAX_DEFINES 512
#define D3DX10_DEFINE_NAME_MAX 64

static struct
{
    char name[D3DX10_DEFINE_NAME_MAX];
    char *value;
} d3dx10_defines[D3DX10_MAX_DEFINES];
static int d3dx10_defcount;

static void d3dx10_clear_defines(void)
{
    int i;
    for (i = 0; i < d3dx10_defcount; i++)
        HeapFree(GetProcessHeap(), 0, d3dx10_defines[i].value);
    d3dx10_defcount = 0;
}

static const char *d3dx10_find_define(const char *name, SIZE_T len)
{
    int i;
    for (i = 0; i < d3dx10_defcount; i++)
    {
        if (strlen(d3dx10_defines[i].name) == len &&
            memcmp(d3dx10_defines[i].name, name, len) == 0)
            return d3dx10_defines[i].value;
    }
    return NULL;
}

static void d3dx10_add_define(const char *name, SIZE_T name_len, const char *value, SIZE_T value_len)
{
    char *copy;
    int i;

    if (!name || !name_len || name_len >= D3DX10_DEFINE_NAME_MAX || d3dx10_defcount >= D3DX10_MAX_DEFINES)
        return;

    for (i = 0; i < d3dx10_defcount; i++)
    {
        if (strlen(d3dx10_defines[i].name) == name_len &&
            memcmp(d3dx10_defines[i].name, name, name_len) == 0)
        {
            HeapFree(GetProcessHeap(), 0, d3dx10_defines[i].value);
            d3dx10_defines[i].value = NULL;
            d3dx10_defcount--;
            d3dx10_defines[i] = d3dx10_defines[d3dx10_defcount];
            break;
        }
    }

    copy = HeapAlloc(GetProcessHeap(), 0, value_len + 1);
    if (!copy)
        return;
    if (value_len)
        memcpy(copy, value, value_len);
    copy[value_len] = 0;

    memcpy(d3dx10_defines[d3dx10_defcount].name, name, name_len);
    d3dx10_defines[d3dx10_defcount].name[name_len] = 0;
    d3dx10_defines[d3dx10_defcount].value = copy;
    d3dx10_defcount++;
}

static void d3dx10_strip_comment_tail(char *value, SIZE_T *value_len)
{
    SIZE_T i;

    for (i = 0; i < *value_len; i++)
    {
        if (value[i] == '/' && i + 1 < *value_len && (value[i + 1] == '/' || value[i + 1] == '*'))
        {
            *value_len = i;
            break;
        }
    }
    while (*value_len && (value[*value_len - 1] == ' ' || value[*value_len - 1] == '\t' ||
                          value[*value_len - 1] == '\r'))
        (*value_len)--;
    value[*value_len] = 0;
}

static void d3dx10_collect_defines(const char *text, SIZE_T len)
{
    SIZE_T pos = 0;

    while (pos < len)
    {
        SIZE_T line_end = pos;
        SIZE_T p = pos;

        while (line_end < len && text[line_end] != '\n')
            line_end++;

        while (p < line_end && (text[p] == ' ' || text[p] == '\t'))
            p++;

        if (line_end - p > 7 && memcmp(text + p, "#define ", 8) == 0)
        {
            p += 8;
            while (p < line_end && (text[p] == ' ' || text[p] == '\t'))
                p++;

            {
                SIZE_T name_start = p;
                while (p < line_end &&
                       ((text[p] >= 'A' && text[p] <= 'Z') ||
                        (text[p] >= 'a' && text[p] <= 'z') ||
                        (text[p] >= '0' && text[p] <= '9') || text[p] == '_'))
                    p++;

                if (p > name_start && p < line_end)
                {
                    SIZE_T value_start = p;
                    while (value_start < line_end && (text[value_start] == ' ' || text[value_start] == '\t'))
                        value_start++;

                    if (value_start < line_end)
                    {
                        char *copy = HeapAlloc(GetProcessHeap(), 0, line_end - value_start + 1);
                        SIZE_T value_len = line_end - value_start;
                        if (copy)
                        {
                            memcpy(copy, text + value_start, value_len);
                            copy[value_len] = 0;
                            d3dx10_strip_comment_tail(copy, &value_len);
                            d3dx10_add_define(text + name_start, p - name_start, copy, value_len);
                            HeapFree(GetProcessHeap(), 0, copy);
                        }
                    }
                }
            }
        }

        pos = line_end + 1;
    }
}

struct d3dx10_expr_state
{
    const char *p;
    const char *end;
    int depth;
};

static void d3dx10_skip_ws(struct d3dx10_expr_state *s)
{
    while (s->p < s->end && (unsigned char)*s->p <= ' ')
        s->p++;
}

static BOOL d3dx10_parse_expr(struct d3dx10_expr_state *s, int *value);

static BOOL d3dx10_parse_primary(struct d3dx10_expr_state *s, int *value)
{
    d3dx10_skip_ws(s);

    if (s->p >= s->end)
        return FALSE;

    if (*s->p == '(')
    {
        BOOL ok;
        s->p++;
        ok = d3dx10_parse_expr(s, value);
        if (!ok)
            return FALSE;
        d3dx10_skip_ws(s);
        if (s->p >= s->end || *s->p != ')')
            return FALSE;
        s->p++;
        return TRUE;
    }

    if (*s->p >= '0' && *s->p <= '9')
    {
        int v = 0;
        while (s->p < s->end && *s->p >= '0' && *s->p <= '9')
        {
            v = v * 10 + (*s->p - '0');
            s->p++;
        }
        *value = v;
        return TRUE;
    }

    if ((*s->p >= 'A' && *s->p <= 'Z') || (*s->p >= 'a' && *s->p <= 'z') || *s->p == '_')
    {
        const char *start = s->p;
        const char *macro;
        BOOL ok;

        while (s->p < s->end &&
               ((*s->p >= 'A' && *s->p <= 'Z') ||
                (*s->p >= 'a' && *s->p <= 'z') ||
                (*s->p >= '0' && *s->p <= '9') || *s->p == '_'))
            s->p++;

        macro = d3dx10_find_define(start, s->p - start);
        if (!macro)
            return FALSE;

        if (s->depth > 16)
            return FALSE;

        {
            struct d3dx10_expr_state nested;
            nested.p = macro;
            nested.end = macro + strlen(macro);
            nested.depth = s->depth + 1;
            ok = d3dx10_parse_expr(&nested, value);
            if (!ok)
                return FALSE;
            d3dx10_skip_ws(&nested);
            return nested.p == nested.end;
        }
    }

    return FALSE;
}

static BOOL d3dx10_parse_term(struct d3dx10_expr_state *s, int *value)
{
    if (!d3dx10_parse_primary(s, value))
        return FALSE;

    for (;;)
    {
        char op;
        int rhs;

        d3dx10_skip_ws(s);
        if (s->p >= s->end || (*s->p != '*' && *s->p != '/'))
            return TRUE;
        op = *s->p++;
        if (!d3dx10_parse_primary(s, &rhs))
            return FALSE;
        if (op == '*')
            *value *= rhs;
        else if (rhs == 0)
            return FALSE;
        else
            *value /= rhs;
    }
}

static BOOL d3dx10_parse_expr(struct d3dx10_expr_state *s, int *value)
{
    if (!d3dx10_parse_term(s, value))
        return FALSE;

    for (;;)
    {
        char op;
        int rhs;

        d3dx10_skip_ws(s);
        if (s->p >= s->end || (*s->p != '+' && *s->p != '-'))
            return TRUE;
        op = *s->p++;
        if (!d3dx10_parse_term(s, &rhs))
            return FALSE;
        if (op == '+')
            *value += rhs;
        else
            *value -= rhs;
    }
}

static void *d3dx10_fold_maxvertexcount(const char *text, SIZE_T len, SIZE_T *out_len)
{
    char *out = NULL;
    SIZE_T cap = 0, out_size = 0, pos = 0;
    const char needle[] = "[maxvertexcount";

    while (pos < len)
    {
        if (len - pos >= sizeof(needle) - 1 && memcmp(text + pos, needle, sizeof(needle) - 1) == 0)
        {
            SIZE_T p = pos + sizeof(needle) - 1;
            SIZE_T open, close, depth = 0;
            int value = 0;
            struct d3dx10_expr_state st;

            while (p < len && (unsigned char)text[p] <= ' ')
                p++;
            if (p < len && text[p] == '(')
            {
                open = p++;
                for (; p < len; p++)
                {
                    if (text[p] == '(')
                        depth++;
                    else if (text[p] == ')')
                    {
                        if (!depth)
                        {
                            close = p;
                            break;
                        }
                        depth--;
                    }
                }
            }
            else
            {
                append_bytes(&out, &out_size, &cap, text + pos, 1);
                pos++;
                continue;
            }

            if (p < len && text[p] == ')')
            {
                st.p = text + open + 1;
                st.end = text + close;
                st.depth = 0;

                if (d3dx10_parse_expr(&st, &value) && st.p == st.end)
                {
                    char replacement[64];
                    int n = snprintf(replacement, sizeof(replacement), "[maxvertexcount(%d)]", value);
                    SIZE_T after = close + 1;
                    append_bytes(&out, &out_size, &cap, replacement, n > 0 ? n : 0);
                    while (after < len && (unsigned char)text[after] <= ' ')
                        after++;
                    if (after < len && text[after] == ']')
                        after++;
                    pos = after;
                    continue;
                }
            }
        }

        append_bytes(&out, &out_size, &cap, text + pos, 1);
        pos++;
    }

    *out_len = out_size;
    return out;
}

static void *strip_system_value_fields(const void *source, SIZE_T len, SIZE_T *out_len)
{
    const char *text = (const char *)source;
    char *out = NULL;
    SIZE_T cap = 0, out_size = 0, pos = 0;

    while (pos < len)
    {
        SIZE_T line_end = pos;
        SIZE_T p = pos;
        BOOL skip = FALSE;

        while (line_end < len && text[line_end] != '\n')
            line_end++;

        for (p = pos; p + 3 < line_end; p++)
        {
            if (text[p] == ':' && (p + 4 < line_end || p + 4 <= line_end))
            {
                SIZE_T q = p + 1;
                while (q < line_end && (text[q] == ' ' || text[q] == '\t'))
                    q++;
                if (q + 2 < line_end && text[q] == 'S' && text[q + 1] == 'V' && text[q + 2] == '_')
                {
                    skip = TRUE;
                    break;
                }
            }
        }

        if (!skip)
            append_bytes(&out, &out_size, &cap, text + pos, line_end - pos);
        pos = line_end;
        if (pos < len)
            pos++;
    }

    *out_len = out_size;
    return out;
}

static HRESULT expand_source(const char *path, int depth, char **buf, SIZE_T *len, SIZE_T *cap)
{
    void *raw;
    SIZE_T size, pos = 0;
    HRESULT hr;
    char *text;

    if (depth > 16)
        return E_FAIL;

    hr = read_file_alloc(path, &raw, &size);
    NV_D3DX10_LOG(stderr, "nv-d3dx10: expand %s hr=%08lx size=%u\n", path,
            (unsigned long)hr, (unsigned)size);
    if (FAILED(hr))
        return hr;

    text = (char *)raw;
    while (pos < size)
    {
        SIZE_T line_end = pos;
        SIZE_T p;

        while (line_end < size && text[line_end] != '\n')
            line_end++;

        p = pos;
        while (p < line_end && (text[p] == ' ' || text[p] == '\t'))
            p++;

        if (line_end - p >= 8 && memcmp(text + p, "#include", 8) == 0)
        {
            p += 8;
            while (p < line_end && (text[p] == ' ' || text[p] == '\t'))
                p++;

            if (p < line_end && (text[p] == '"' || text[p] == '<'))
            {
                char open = text[p];
                char close = open == '"' ? '"' : '>';
                char name[MAX_PATH];
                char candidate[MAX_PATH];
                SIZE_T name_start = ++p;
                SIZE_T name_len = 0;

                while (p < line_end && text[p] != close)
                    p++;
                name_len = p - name_start;
                if (name_len < sizeof(name))
                {
                    memcpy(name, text + name_start, name_len);
                    name[name_len] = 0;

                    if (p < line_end)
                        p++;
                    while (p < line_end && text[p] != '\n')
                        p++;

                    if (resolve_include_path(path, name, candidate, sizeof(candidate)))
                    {
                        append_bytes(buf, len, cap, "\n", 1);
                        expand_source(candidate, depth + 1, buf, len, cap);
                        append_bytes(buf, len, cap, "\n", 1);
                        pos = p;
                        if (pos < size && text[pos] == '\n')
                            pos++;
                        continue;
                    }
                }
            }
        }

        append_bytes(buf, len, cap, text + pos, line_end - pos);
        pos = line_end;
        if (pos < size && text[pos] == '\n')
            append_bytes(buf, len, cap, "\n", 1);
        if (pos < size)
            pos++;
    }

    HeapFree(GetProcessHeap(), 0, raw);
    NV_D3DX10_LOG(stderr, "nv-d3dx10: expand done %s len=%u\n", path, (unsigned)*len);
    return S_OK;
}

static const void *choose_include(const void *app_include)
{
    return app_include ? app_include : (const void *)&d3dx10_include;
}

static void *strip_comments(const void *source, SIZE_T len, SIZE_T *out_len)
{
    const char *text = (const char *)source;
    char *out = NULL;
    SIZE_T cap = 0, out_size = 0, pos = 0;

    while (pos < len)
    {
        if (pos + 1 < len && text[pos] == '/' && text[pos + 1] == '/')
        {
            while (pos < len && text[pos] != '\n')
                pos++;
            if (pos < len)
            {
                append_bytes(&out, &out_size, &cap, "\n", 1);
                pos++;
            }
            continue;
        }

        if (pos + 1 < len && text[pos] == '/' && text[pos + 1] == '*')
        {
            pos += 2;
            while (pos + 1 < len && !(text[pos] == '*' && text[pos + 1] == '/'))
            {
                if (text[pos] == '\r' || text[pos] == '\n')
                    append_bytes(&out, &out_size, &cap, "\n", 1);
                else
                    append_bytes(&out, &out_size, &cap, " ", 1);
                pos++;
            }
            if (pos + 1 < len)
                pos += 2;
            else
                pos = len;
            append_bytes(&out, &out_size, &cap, " ", 1);
            continue;
        }

        if (text[pos] == '\r')
        {
            append_bytes(&out, &out_size, &cap, " ", 1);
            pos++;
            continue;
        }

        append_bytes(&out, &out_size, &cap, text + pos, 1);
        pos++;
    }

    *out_len = out_size;
    return out;
}

static const char *get_module_dir(void)
{
    return d3dx10_module_dir;
}

static HRESULT read_file_one(const char *name, void **data, SIZE_T *size);
static HRESULT read_file_alloc(const char *name, void **data, SIZE_T *size);

static BOOL str_contains_ci(const char *hay, const char *needle)
{
    if (!hay || !needle)
        return FALSE;
    while (*hay) {
        const char *h = hay;
        const char *n = needle;
        while (*h && *n && tolower((unsigned char)*h) == tolower((unsigned char)*n)) {
            h++;
            n++;
        }
        if (!*n)
            return TRUE;
        hay++;
    }
    return FALSE;
}

static SIZE_T find_sub(const char *hay, SIZE_T hay_len, const char *needle)
{
    SIZE_T needle_len = strlen(needle);
    SIZE_T i;

    if (!hay || !needle || needle_len == 0 || hay_len < needle_len)
        return SIZE_MAX;

    for (i = 0; i + needle_len <= hay_len; i++) {
        if (memcmp(hay + i, needle, needle_len) == 0)
            return i;
    }
    return SIZE_MAX;
}

static void *replace_all(const char *src, SIZE_T src_len, const char *needle, const char *repl, SIZE_T *out_len)
{
    SIZE_T needle_len = strlen(needle);
    SIZE_T repl_len = strlen(repl);
    SIZE_T cap = src_len + 1024;
    char *out;
    SIZE_T in_pos = 0, out_pos = 0;

    if (!src || !out_len)
        return NULL;

    out = HeapAlloc(GetProcessHeap(), 0, cap);
    if (!out)
        return NULL;

    while (in_pos < src_len) {
        SIZE_T hit = find_sub(src + in_pos, src_len - in_pos, needle);
        SIZE_T copy_len;

        if (hit == SIZE_MAX)
            hit = src_len - in_pos;

        copy_len = hit;
        if (out_pos + copy_len + repl_len + 1 >= cap) {
            char *grown = HeapAlloc(GetProcessHeap(), 0, cap * 2);
            if (!grown) {
                HeapFree(GetProcessHeap(), 0, out);
                return NULL;
            }
            memcpy(grown, out, out_pos);
            HeapFree(GetProcessHeap(), 0, out);
            out = grown;
            cap *= 2;
        }

        memcpy(out + out_pos, src + in_pos, copy_len);
        out_pos += copy_len;
        in_pos += copy_len;

        if (in_pos < src_len) {
            memcpy(out + out_pos, repl, repl_len);
            out_pos += repl_len;
            in_pos += needle_len;
        }
    }

    *out_len = out_pos;
    return out;
}

static BOOL shader_needs_is_dx(const char *file)
{
    if (!file)
        return TRUE;
    return TRUE;
}

static const char *dx_prefix_for_file(const char *file, SIZE_T *out_prefix_len)
{
    static const char prefixAll[] = "#define IS_DX 1\n";

    (void)file;
    *out_prefix_len = sizeof(prefixAll) - 1;
    return prefixAll;
}

static void *prepend_dx_define(void *buf, SIZE_T len, SIZE_T *out_len, const char *file)
{
    SIZE_T prefix_len = 0;
    const char *prefix = dx_prefix_for_file(file, &prefix_len);
    SIZE_T cap;
    char *out;

    if (!out_len)
        return buf;

    if (!shader_needs_is_dx(file)) {
        *out_len = len;
        return buf;
    }

    cap = len + prefix_len + 1;
    out = HeapAlloc(GetProcessHeap(), 0, cap);
    if (!out) {
        *out_len = len;
        return buf;
    }

    memcpy(out, prefix, prefix_len);
    if (buf && len)
        memcpy(out + prefix_len, buf, len);

    *out_len = cap - 1;
    return out;
}

static HRESULT call_d3dcompile(const void *src, SIZE_T size, const char *name,
                               const void *defines, const void *include,
                               const char *entry, const char *target,
                               UINT flags1, UINT flags2, blob_t *code, blob_t *error);

static HMODULE get_d3dx10_43(void)
{
    if (!d3dx10_43_module)
    {
        d3dx10_43_module = GetModuleHandleA("d3dx10_43.dll");
        if (!d3dx10_43_module)
            d3dx10_43_module = LoadLibraryA("d3dx10_43.dll");
    }
    return d3dx10_43_module;
}

static HMODULE get_d3dcompiler(void)
{
    static const char *names[] =
    {
        "d3dcompiler_47.dll",
        "d3dcompiler_43.dll",
        "d3dcompiler.dll",
        "d3dcompiler_42.dll",
        NULL
    };
    int i;

    if (!d3dcompiler_module)
    {
        for (i = 0; names[i]; i++)
        {
            d3dcompiler_module = GetModuleHandleA(names[i]);
            if (!d3dcompiler_module)
                d3dcompiler_module = LoadLibraryA(names[i]);
            if (d3dcompiler_module)
                break;
        }
    }
    return d3dcompiler_module;
}

static void *get_export(HMODULE module, const char *name)
{
    if (!module)
        return NULL;
    return (void *)GetProcAddress(module, name);
}

static void dump_blob(const char *where, int call, blob_t *pp)
{
    void **vtable;
    void *(WINAPI *get_pointer)(void *);
    SIZE_T (WINAPI *get_size)(void *);
    void *obj;
    const char *text;
    SIZE_T size;

    if (!nv_d3dx10_verbose() || !pp || !*pp)
        return;

    obj = *pp;
    NV_D3DX10_LOG(stderr, "nv-d3dx10: %s #%d blob object=%p vtable=%p\n", where, call, obj, *(void **)obj);
    vtable = *(void ***)obj;
    if (!vtable)
        return;

    get_pointer = (void *(WINAPI *)(void *))vtable[3];
    get_size = (SIZE_T (WINAPI *)(void *))vtable[4];
    text = get_pointer(obj);
    size = get_size(obj);

    NV_D3DX10_LOG(stderr, "nv-d3dx10: %s #%d blob:\n", where, call);
    if (text && size)
        fwrite(text, 1, size < 4096 ? size : 4096, stderr);
    NV_D3DX10_LOG(stderr, "\nnv-d3dx10: %s #%d blob end\n", where, call);
    fflush(stderr);
}

static HRESULT call_d3dcompile_from_file(const char *file, const void *defines,
                                         const void *include, const char *entry,
                                         const char *target, UINT flags1, UINT flags2,
                                         blob_t *code, blob_t *error)
{
    d3dcompilefromfile_t proc;
    HMODULE module = get_d3dcompiler();

    HRESULT hr;

    proc = (d3dcompilefromfile_t)get_export(module, "D3DCompileFromFile");
    if (!proc)
    {
        NV_D3DX10_LOG(stderr, "nv-d3dx10: D3DCompileFromFile not available\n");
        return E_NOTIMPL;
    }

    hr = proc(file, defines, choose_include(include), entry, target, flags1, flags2, code, error);
    if (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
        hr == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND))
    {
        void *src = NULL;
        SIZE_T size = 0;

        if (SUCCEEDED(read_file_alloc(file, &src, &size)))
            hr = call_d3dcompile(src, size, file, defines, choose_include(include), entry, target,
                                 flags1, flags2, code, error);
        if (src)
            HeapFree(GetProcessHeap(), 0, src);
    }
    return hr;
}

static HRESULT call_d3dcompile(const void *src, SIZE_T size, const char *name,
                               const void *defines, const void *include,
                               const char *entry, const char *target,
                               UINT flags1, UINT flags2, blob_t *code, blob_t *error)
{
    d3dcompile_t proc;
    HMODULE module = get_d3dcompiler();

    proc = (d3dcompile_t)get_export(module, "D3DCompile");
    if (!proc)
        return E_NOTIMPL;

    return proc(src, size, name, defines, include, entry, target, flags1, flags2, code, error);
}

static HRESULT call_d3dcreate_blob(SIZE_T size, blob_t *blob)
{
    d3dcreateblob_t proc;
    HMODULE module = get_d3dcompiler();

    proc = (d3dcreateblob_t)get_export(module, "D3DCreateBlob");
    if (!proc)
        return E_NOTIMPL;

    return proc(size, blob);
}

static HRESULT call_d3dpreprocess(const void *src, SIZE_T size, const char *name,
                                  const void *defines, const void *include,
                                  blob_t *code, blob_t *error)
{
    d3dpreprocess_t proc;
    HMODULE module = get_d3dcompiler();

    proc = (d3dpreprocess_t)get_export(module, "D3DPreprocess");
    if (!proc)
        return E_NOTIMPL;

    return proc(src, size, name, defines, include, code, error);
}

static HRESULT read_file_one(const char *name, void **data, SIZE_T *size)
{
    HANDLE handle;
    LARGE_INTEGER sz;
    DWORD read;
    void *buffer;

    if (!name || !data || !size)
        return E_INVALIDARG;

    handle = CreateFileA(name, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                         FILE_ATTRIBUTE_NORMAL, NULL);
    if (handle == INVALID_HANDLE_VALUE)
        return HRESULT_FROM_WIN32(GetLastError());

    if (!GetFileSizeEx(handle, &sz) || sz.QuadPart < 0 || sz.QuadPart > 0x7fffffff)
    {
        CloseHandle(handle);
        return E_INVALIDARG;
    }

    buffer = HeapAlloc(GetProcessHeap(), 0, (SIZE_T)sz.QuadPart + 1);
    if (!buffer)
    {
        CloseHandle(handle);
        return E_OUTOFMEMORY;
    }

    if (!ReadFile(handle, buffer, (DWORD)sz.QuadPart, &read, NULL) || read != (DWORD)sz.QuadPart)
    {
        HeapFree(GetProcessHeap(), 0, buffer);
        CloseHandle(handle);
        return E_FAIL;
    }

    CloseHandle(handle);
    ((char *)buffer)[(SIZE_T)sz.QuadPart] = 0;
    *data = buffer;
    *size = (SIZE_T)sz.QuadPart;
    return S_OK;
}

static HRESULT read_file_alloc(const char *name, void **data, SIZE_T *size)
{
    char alt[MAX_PATH];
    HRESULT hr;

    if (!name || !data || !size)
        return E_INVALIDARG;

    hr = read_file_one(name, data, size);
    if (SUCCEEDED(hr))
        return S_OK;

    if (name[0] == '\\' || (name[1] == ':' && name[2] == '\\'))
        return hr;

    if (get_module_dir()[0])
    {
        snprintf(alt, sizeof(alt), "%s\\%s", get_module_dir(), name);
        NV_D3DX10_LOG(stderr, "nv-d3dx10: read fallback %s -> %s\n", name, alt);
        return read_file_one(alt, data, size);
    }
    NV_D3DX10_LOG(stderr, "nv-d3dx10: read no module dir for %s\n", name);
    return hr;
}

static const char *d3dx10_read_string(const char *s)
{
    unsigned char c;
    if (!s)
        return NULL;

    c = (unsigned char)s[0];
    if (c >= 0x20 && c < 0x7f)
        return s;

    {
        const char *inner = *(const char *const *)s;
        if (inner)
        {
            c = (unsigned char)inner[0];
            if (c >= 0x20 && c < 0x7f)
                return inner;
        }
    }
    return NULL;
}

static const char *map_profile_name(const char *profile)
{
    if (!profile)
        return NULL;

    if (!_stricmp(profile, "psh") || !_stricmp(profile, "ps") || !_stricmp(profile, "ps_4"))
        return "ps_4_0";
    if (!_stricmp(profile, "vsh") || !_stricmp(profile, "vs") || !_stricmp(profile, "vs_4"))
        return "vs_4_0";
    if (!_stricmp(profile, "gsh") || !_stricmp(profile, "gs") || !_stricmp(profile, "gs_4") ||
        !_stricmp(profile, "gp") || !_stricmp(profile, "gp_4"))
        return "gs_4_0";

    if (!_stricmp(profile, "vs_2_a") || !_stricmp(profile, "ps_2_a"))
        return _stricmp(profile, "vs_2_a") ? "ps_2_0" : "vs_2_0";

    return profile;
}

static const char *infer_profile_from_file(const char *file)
{
    const char *dot = file ? strrchr(file, '.') : NULL;

    if (!dot)
        return "vs_4_0";
    if (!_stricmp(dot, ".vsh"))
        return "vs_4_0";
    if (!_stricmp(dot, ".psh"))
        return "ps_4_0";
    if (!_stricmp(dot, ".gsh"))
        return "gs_4_0";
    if (!_strnicmp(dot, ".fp", 3))
        return "ps_4_0";
    if (!_strnicmp(dot, ".vp", 3))
        return "vs_4_0";
    if (!_strnicmp(dot, ".gp", 3) || !_strnicmp(dot, ".gs", 3))
        return "gs_4_0";
    return "vs_4_0";
}

static const char *effective_profile(const char *arg_profile, const char *file)
{
    const char *profile;

    profile = d3dx10_read_string(arg_profile);
    profile = map_profile_name(profile);
    if (!profile)
        return infer_profile_from_file(file);

    if ((profile[0] == 'v' || profile[0] == 'p' ||
         profile[0] == 'g' || profile[0] == 'h' ||
         profile[0] == 'd' || profile[0] == 'c') &&
        profile[1] == 's' && profile[2] == '_')
        return profile;

    return infer_profile_from_file(file);
}

static const char *effective_profile_two(const void *arg2, const char *arg5, const char *file)
{
    const char *profile;

    profile = d3dx10_read_string(arg5);
    if (!profile && arg2)
        profile = d3dx10_read_string(*(const char *const *)arg2);
    profile = map_profile_name(profile);

    if (profile &&
        ((profile[0] == 'v' || profile[0] == 'p' ||
          profile[0] == 'g' || profile[0] == 'h' ||
          profile[0] == 'd' || profile[0] == 'c') &&
         profile[1] == 's' && profile[2] == '_'))
        return profile;

    return infer_profile_from_file(file);
}

#ifdef NV_DEBUG_COMPILE_ARGS
#define D3DX10_COMPILE_IMPL_NAME D3DX10CompileShaderFromFileA_impl
#else
#define D3DX10_COMPILE_IMPL_NAME D3DX10CompileShaderFromFileA
#endif

#ifdef NV_DEBUG_COMPILE_ARGS
HRESULT __cdecl D3DX10CompileShaderFromFileA(void *a1, void *a2, void *a3, void *a4,
                                             void *a5, void *a6, void *a7, void *a8,
                                             void *a9, void *a10, void *a11,
                                             void *a12, void *a13)
{
    static int calls;
    void *all[13] = {a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13};
    int i;

    NV_D3DX10_LOG(stderr, "nv-d3dx10: compileA debug #%d raw args\n", calls++);
    for (i = 0; i < 13; i++)
    {
        fprintf(stderr, "  #%d %p", i + 1, all[i]);
        if ((unsigned char)all[i] > 0x20 && (unsigned char *)all[i])
        {
            unsigned char c = (unsigned char)*((unsigned char *)all[i]);
            if (c >= 0x20 && c < 0x7f)
                fprintf(stderr, " str=%s", (char *)all[i]);
        }
        fprintf(stderr, "\n");
    }
    fflush(stderr);
    return S_OK;
}
#endif

HRESULT WINAPI D3DX10_COMPILE_IMPL_NAME(const char *file, const void *arg2,
                                        const void *include, const char *entry,
                                        const char *profile_arg, UINT flags1,
                                        UINT flags2, blob_t *code, blob_t *error)
{
    const char *target = effective_profile_two(arg2, profile_arg, file);
    HRESULT hr;
    static int calls;
    DWORD t0 = GetTickCount();
    DWORD t_expand = 0, t_fold = 0, t_sem = 0, t_compile = 0;

    (void)include;
    set_current_dir_from_file(file);

    if (calls < 200)
        NV_D3DX10_LOG(stderr, "nv-d3dx10: compileA #%d file=%s arg2=%p target=%s entry=%s flags=%x/%x code=%p err=%p\n",
                calls, file ? file : "(null)", arg2, target,
                entry ? entry : "(null)", flags1, flags2, (void *)code, (void *)error);
    calls++;

    {
        char *source = NULL;
        SIZE_T size = 0, cap = 0;
        HRESULT expand = expand_source(file, 0, &source, &size, &cap);

        t_expand = GetTickCount();
        if (SUCCEEDED(expand))
        {
            void *folded = NULL;
            void *patched = NULL;
            SIZE_T folded_size = 0, patched_size = 0;

            d3dx10_clear_defines();
            d3dx10_collect_defines(source, size);
            NV_D3DX10_LOG(stderr, "nv-d3dx10: step fold #%d\n", calls - 1);
            folded = d3dx10_fold_maxvertexcount(source, size, &folded_size);
            t_fold = GetTickCount();
            NV_D3DX10_LOG(stderr, "nv-d3dx10: step fold done #%d ptr=%p len=%u\n", calls - 1, folded, (unsigned)folded_size);
            if (!folded)
                folded = source;
            NV_D3DX10_LOG(stderr, "nv-d3dx10: step semantics #%d\n", calls - 1);
            patched = replace_legacy_semantics(folded, folded_size, target, FALSE, &patched_size);
            t_sem = GetTickCount();
            NV_D3DX10_LOG(stderr, "nv-d3dx10: step semantics done #%d ptr=%p len=%u\n", calls - 1, patched, (unsigned)patched_size);
            if (!patched)
                patched = folded;
            if (!patched)
                patched_size = 0;

            if (calls <= 200)
            {
                NV_D3DX10_LOG(stderr, "nv-d3dx10: expanded source #%d len=%u patched=%u target=%s first=%.*s\n",
                        calls - 1, (unsigned)size, (unsigned)patched_size, target,
                        (int)(patched_size < 1000 ? patched_size : 1000), patched ? (const char *)patched : "");

                if (nv_d3dx10_verbose())
                {
                    char header[256];
                    snprintf(header, sizeof(header),
                             "\n=== compile #%d file=%s target=%s len=%u patched=%u ===\n",
                             calls - 1, file ? file : "(null)", target, (unsigned)size, (unsigned)patched_size);
                    d3dx10_append_log("nv_d3dx10_expanded.log", header, patched, patched_size);
                }
            }

            void *with_dx = NULL;
            SIZE_T with_dx_size = 0;

            with_dx = prepend_dx_define(patched, patched_size, &with_dx_size, file);

            unsigned long long key = 0;
            BOOL cached = FALSE;
            if (nv_d3dx10_cache_enabled())
            {
                key = d3dx10_compile_key(with_dx, with_dx_size, file,
                                         entry ? entry : "main", target, flags1, flags2);
                cached = d3dx10_cache_load(key, code);
                if (cached && error)
                    *error = NULL;
            }

            if (!cached)
                hr = call_d3dcompile(with_dx, with_dx_size, file, NULL, NULL,
                                     entry ? entry : "main", target, flags1, flags2, code, error);
            else
                hr = S_OK;

            if (SUCCEEDED(hr) && !cached)
                d3dx10_cache_store(key, code);

            t_compile = GetTickCount();
            if (nv_d3dx10_verbose())
            {
                NV_D3DX10_LOG(stderr, "nv-d3dx10: compileA # done %d total=%lu expand=%lu fold=%lu sem=%lu dcompile=%lu cached=%d len=%u target=%s\n",
                        calls - 1, (unsigned long)(t_compile - t0),
                        (unsigned long)(t_expand - t0),
                        (unsigned long)(t_fold - t_expand),
                        (unsigned long)(t_sem - t_fold),
                        (unsigned long)(t_compile - t_sem),
                        cached,
                        (unsigned)with_dx_size, target);
            }
            if (with_dx != patched)
                HeapFree(GetProcessHeap(), 0, with_dx);
            if (patched != folded)
                HeapFree(GetProcessHeap(), 0, patched);
            if (folded != source)
                HeapFree(GetProcessHeap(), 0, folded);
        }
        else
        {
            hr = expand;
        }
        HeapFree(GetProcessHeap(), 0, source);
    }
    if (FAILED(hr) || calls <= 200)
    {
        NV_D3DX10_LOG(stderr, "nv-d3dx10: compileA #%d hr=%08lx code=%p err=%p\n",
                calls - 1, (unsigned long)hr, code ? *code : NULL, error ? *error : NULL);
        if (nv_d3dx10_verbose() && SUCCEEDED(hr) && code && *code)
        {
            void *obj = *code;
            void **vtable = *(void ***)obj;
            const void *(WINAPI *get_pointer)(void *) = (const void *(WINAPI *)(void *))vtable[3];
            SIZE_T (WINAPI *get_size)(void *) = (SIZE_T (WINAPI *)(void *))vtable[4];
            const void *bytes = get_pointer(obj);
            SIZE_T size = get_size(obj);

            if (bytes && size)
                d3dx10_write_cso(calls - 1, bytes, size);
        }
        if (FAILED(hr))
            dump_blob("compileA error", calls - 1, error);
    }
    return hr;
}

HRESULT WINAPI D3DX10CompileShaderFromMemory(const void *src, SIZE_T size, const void *arg2,
                                             const void *include, const char *entry,
                                             const char *profile_arg,
                                             UINT flags1, UINT flags2,
                                             blob_t *code, blob_t *error)
{
    const char *target = effective_profile_two(arg2, profile_arg, NULL);
    HRESULT hr;
    static int calls;

    if (calls < 100)
        NV_D3DX10_LOG(stderr, "nv-d3dx10: compileMem #%d size=%u target=%s entry=%s code=%p err=%p first=%.80s\n",
                calls, (unsigned)size, target, entry ? entry : "(null)",
                (void *)code, (void *)error, src ? (const char *)src : "");
    calls++;

    (void)include;

    {
        void *with_dx = NULL;
        SIZE_T with_dx_size = 0;
        unsigned long long key = 0;
        BOOL cached = FALSE;

        with_dx = prepend_dx_define((void *)src, size, &with_dx_size, NULL);

        if (nv_d3dx10_cache_enabled())
        {
            key = d3dx10_compile_key(with_dx, with_dx_size, NULL,
                                     entry ? entry : "main", target, flags1, flags2);
            cached = d3dx10_cache_load(key, code);
            if (cached && error)
                *error = NULL;
        }

        if (!cached)
            hr = call_d3dcompile(with_dx, with_dx_size, NULL, NULL, NULL, entry ? entry : "main",
                                 target, flags1, flags2, code, error);
        else
            hr = S_OK;

        if (SUCCEEDED(hr) && !cached)
            d3dx10_cache_store(key, code);

        if (with_dx != (void *)src)
            HeapFree(GetProcessHeap(), 0, with_dx);
    }

    if (calls <= 100)
    {
        NV_D3DX10_LOG(stderr, "nv-d3dx10: compileMem #%d hr=%08lx code=%p err=%p\n",
                calls - 1, (unsigned long)hr, code ? *code : NULL, error ? *error : NULL);

        if (nv_d3dx10_verbose() && SUCCEEDED(hr) && code && *code)
        {
            void *obj = *code;
            void **vtable = *(void ***)obj;
            const void *(WINAPI *get_pointer)(void *) = (const void *(WINAPI *)(void *))vtable[3];
            SIZE_T (WINAPI *get_size)(void *) = (SIZE_T (WINAPI *)(void *))vtable[4];
            const void *bytes = get_pointer(obj);
            SIZE_T byteSize = get_size(obj);

            if (bytes && byteSize)
            {
                char path[MAX_PATH];
                FILE *fp;

                if (d3dx10_module_dir[0])
                    snprintf(path, sizeof(path), "%s\\nv_d3dx10_mem_shader_%03d.cso",
                             d3dx10_module_dir, calls - 1);
                else
                    snprintf(path, sizeof(path), "nv_d3dx10_mem_shader_%03d.cso", calls - 1);
                fp = fopen(path, "wb");
                if (fp)
                {
                    fwrite(bytes, 1, byteSize, fp);
                    fclose(fp);
                }
            }
        }
    }

    return hr;
}

#ifdef NV_DEBUG_PREPROCESS_ARGS
#define D3DX10_PREPROC_IMPL_NAME D3DX10PreprocessShaderFromFileA_impl
#else
#define D3DX10_PREPROC_IMPL_NAME D3DX10PreprocessShaderFromFileA
#endif

#ifdef NV_DEBUG_PREPROCESS_ARGS
HRESULT __cdecl D3DX10PreprocessShaderFromFileA(void *a1, void *a2, void *a3, void *a4,
                                                void *a5, void *a6, void *a7, void *a8,
                                                void *a9, void *a10)
{
    static int calls;
    void *all[10] = {a1,a2,a3,a4,a5,a6,a7,a8,a9,a10};
    int i;

    NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocessA debug #%d raw args\n", calls++);
    for (i = 0; i < 10; i++)
    {
        fprintf(stderr, "  #%d %p", i + 1, all[i]);
        if ((unsigned char)all[i] > 0x20 && (unsigned char *)all[i])
        {
            unsigned char c = (unsigned char)*((unsigned char *)all[i]);
            if (c >= 0x20 && c < 0x7f)
                fprintf(stderr, " str=%s", (char *)all[i]);
        }
        fprintf(stderr, "\n");
    }
    fflush(stderr);
    return S_OK;
}
#endif

HRESULT WINAPI D3DX10_PREPROC_IMPL_NAME(const char *file, UINT flags,
                                               const void *defines, const void *include,
                                               blob_t *code, blob_t *error)
{
    void *src = NULL;
    SIZE_T size = 0;
    HRESULT hr = read_file_alloc(file, &src, &size);
    static int calls;

    if (calls < 20)
        NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocessFile #%d file=%s flags=%x size=%u code=%p err=%p\n",
                calls, file ? file : "(null)", flags, (unsigned)size, (void *)code, (void *)error);
    calls++;

    if (SUCCEEDED(hr))
    {
        char *expanded = NULL;
        SIZE_T expanded_size = 0, expanded_cap = 0;
        HRESULT expand = expand_source(file, 0, &expanded, &expanded_size, &expanded_cap);

        set_current_dir_from_file(file);
        if (SUCCEEDED(expand))
        {
            hr = call_d3dpreprocess(expanded, expanded_size, file, defines, NULL, code, error);

            if (SUCCEEDED(hr) && error && *error)
            {
                void *err_obj = *error;
                void **err_vtable = *(void ***)err_obj;
                void (WINAPI *err_release)(void *) = (void (WINAPI *)(void *))err_vtable[2];
                if (err_release)
                    err_release(err_obj);
                *error = NULL;
            }

            if (SUCCEEDED(hr) && code && *code)
            {
                void *pre_obj = *code;
                void **pre_vtable = *(void ***)pre_obj;
                const char *(WINAPI *pre_pointer)(void *) = (const char *(WINAPI *)(void *))pre_vtable[3];
                SIZE_T (WINAPI *pre_size)(void *) = (SIZE_T (WINAPI *)(void *))pre_vtable[4];
                void (WINAPI *pre_release)(void *) = (void (WINAPI *)(void *))pre_vtable[2];
                const char *pre_text = pre_pointer(pre_obj);
                SIZE_T pre_len = pre_size(pre_obj);

                NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocess native output #%d file=%s size=%u\n",
                        calls - 1, file ? file : "(null)", (unsigned)pre_len);

                if (pre_text && pre_len && nv_d3dx10_verbose())
                {
                    char header[256];
                    snprintf(header, sizeof(header),
                             "\n=== preprocess #%d file=%s size=%u ===\n",
                             calls - 1, file ? file : "(null)", (unsigned)pre_len);
                    d3dx10_append_log("nv_d3dx10_preprocess.log", header, pre_text, pre_len);
                }

                if (pre_text && pre_len)
                {
                    void *stripped = strip_system_value_fields(pre_text, pre_len, &expanded_size);
                    const char *final_source = stripped ? stripped : pre_text;
                    SIZE_T final_source_len = stripped ? expanded_size : pre_len;
                    void *patched = replace_legacy_semantics(final_source, final_source_len, NULL, TRUE, &expanded_size);
                    const void *final_text = patched ? patched : final_source;
                    SIZE_T final_len = patched ? expanded_size : final_source_len;
                    blob_t new_blob = NULL;
                    HRESULT create;

                    if (final_len == 0)
                    {
                        if (patched)
                            HeapFree(GetProcessHeap(), 0, patched);
                        if (stripped)
                            HeapFree(GetProcessHeap(), 0, stripped);
                        hr = E_FAIL;
                    }
                    else
                    {
                        create = call_d3dcreate_blob(final_len + 1, &new_blob);
                        if (SUCCEEDED(create) && new_blob)
                        {
                            void **new_vtable = *(void ***)new_blob;
                            void *(WINAPI *new_pointer)(void *) = (void *(WINAPI *)(void *))new_vtable[3];
                            void *dst = new_pointer(new_blob);

                            if (dst)
                            {
                                memcpy(dst, final_text, final_len + 1);

                                if (nv_d3dx10_verbose())
                                {
                                    char header[256];
                                    snprintf(header, sizeof(header),
                                             "\n=== final preprocess #%d file=%s size=%u ===\n",
                                             calls - 1, file ? file : "(null)", (unsigned)final_len);
                                    d3dx10_append_log("nv_d3dx10_final.log", header, final_text, final_len);
                                }

                                if (nv_d3dx10_verbose() && calls <= 3)
                                {
                                    SIZE_T k;
                                    NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocess wrapped bytes size=%u first=",
                                            (unsigned)final_len);
                                    for (k = 0; k < final_len && k < 160; k++)
                                        NV_D3DX10_LOG(stderr, "%02x ", (unsigned char)((const char *)final_text)[k]);
                                    NV_D3DX10_LOG(stderr, "\n");
                                }
                                if (pre_release)
                                    pre_release(pre_obj);
                                *code = new_blob;
                                hr = S_OK;
                            }
                            else
                                hr = E_FAIL;
                        }
                        else
                            hr = create;
                    }
                    if (patched)
                        HeapFree(GetProcessHeap(), 0, patched);
                    if (stripped)
                        HeapFree(GetProcessHeap(), 0, stripped);
                }
            }
        }
        else
            hr = expand;
        HeapFree(GetProcessHeap(), 0, expanded);
    }
    if (SUCCEEDED(hr))
        dump_blob("preprocessFile success", calls - 1, code);
    if (FAILED(hr) || calls <= 80)
    {
        NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocessFile #%d hr=%08lx code=%p err=%p\n",
                calls - 1, (unsigned long)hr, code ? *code : NULL, error ? *error : NULL);
        if (FAILED(hr))
            dump_blob("preprocessFile error", calls - 1, error);
    }
    HeapFree(GetProcessHeap(), 0, src);
    return hr;
}

static SIZE_T nv_strlen_bytes(const char *s)
{
    const char *p = s;
    while (*p)
        p++;
    return (SIZE_T)(p - s);
}

HRESULT WINAPI D3DX10PreprocessShaderFromMemory(const void *src, const char *name,
                                                const void *defines, const void *include,
                                                blob_t *code, blob_t *error)
{
    SIZE_T size = src ? nv_strlen_bytes((const char *)src) : 0;
    HRESULT hr;
    static int calls;

    if (calls < 20)
        NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocessMem #%d name=%s size=%u code=%p err=%p\n",
                calls, name ? name : "(null)", (unsigned)size, (void *)code, (void *)error);
    calls++;

    hr = call_d3dpreprocess(src, size, name, defines, include, code, error);
    if (calls <= 20)
        NV_D3DX10_LOG(stderr, "nv-d3dx10: preprocessMem #%d hr=%08lx code=%p err=%p\n",
                calls - 1, (unsigned long)hr, code ? *code : NULL, error ? *error : NULL);
    return hr;
}

HRESULT WINAPI D3DX10CreateFontA(void *device, int height, unsigned width, unsigned weight,
                                 unsigned mip_levels, int italic, unsigned charset,
                                 unsigned output_precision, unsigned quality,
                                 unsigned pitch_family, const char *face_name, void **font)
{
    create_font_a_t proc = (create_font_a_t)get_export(get_d3dx10_43(), "D3DX10CreateFontA");
    NV_D3DX10_LOG(stderr, "nv-d3dx10: CreateFontA device=%p face=%s font=%p\n",
            device, face_name ? face_name : "(null)", font ? *font : NULL);
    if (!proc)
        return E_NOTIMPL;
    {
        HRESULT hr = proc(device, height, width, weight, mip_levels, italic, charset,
                          output_precision, quality, pitch_family, face_name, font);
        NV_D3DX10_LOG(stderr, "nv-d3dx10: CreateFontA hr=%08lx font=%p\n",
                (unsigned long)hr, font ? *font : NULL);
        return hr;
    }
}

HRESULT WINAPI D3DX10CreateSprite(void *device, unsigned flags, void **sprite)
{
    create_sprite_t proc = (create_sprite_t)get_export(get_d3dx10_43(), "D3DX10CreateSprite");
    NV_D3DX10_LOG(stderr, "nv-d3dx10: CreateSprite device=%p flags=%x sprite=%p\n",
            device, flags, sprite ? *sprite : NULL);
    if (!proc)
        return E_NOTIMPL;
    {
        HRESULT hr = proc(device, flags, sprite);
        NV_D3DX10_LOG(stderr, "nv-d3dx10: CreateSprite hr=%08lx sprite=%p\n",
                (unsigned long)hr, sprite ? *sprite : NULL);
        return hr;
    }
}

HRESULT WINAPI D3DX10SaveTextureToFileA(void *device, void *resource, const char *file)
{
    save_file_a_t proc = (save_file_a_t)get_export(get_d3dx10_43(), "D3DX10SaveTextureToFileA");
    if (!proc)
        return E_NOTIMPL;
    return proc(device, resource, file);
}

HRESULT WINAPI D3DX10SaveTextureToFileW(void *device, void *resource, const WCHAR *file)
{
    save_file_a_t proc = (save_file_a_t)get_export(get_d3dx10_43(), "D3DX10SaveTextureToFileW");
    if (!proc)
        return E_NOTIMPL;
    return proc(device, resource, (const char *)file);
}

HRESULT WINAPI D3DX10SaveTextureToMemory(void *device, void *resource, blob_t *code,
                                         unsigned format)
{
    save_memory_t proc = (save_memory_t)get_export(get_d3dx10_43(), "D3DX10SaveTextureToMemory");
    if (!proc)
        return E_NOTIMPL;
    return proc(device, resource, code, format);
}

void *WINAPI D3DXMatrixRotationX(void *out, float angle)
{
    matrix_float_t proc = (matrix_float_t)get_export(get_d3dx10_43(), "D3DXMatrixRotationX");
    return proc ? proc(out, angle) : out;
}

void *WINAPI D3DXMatrixRotationY(void *out, float angle)
{
    matrix_float_t proc = (matrix_float_t)get_export(get_d3dx10_43(), "D3DXMatrixRotationY");
    return proc ? proc(out, angle) : out;
}

void *WINAPI D3DXMatrixRotationZ(void *out, float angle)
{
    matrix_float_t proc = (matrix_float_t)get_export(get_d3dx10_43(), "D3DXMatrixRotationZ");
    return proc ? proc(out, angle) : out;
}

void *WINAPI D3DXMatrixScaling(void *out, float x, float y, float z)
{
    matrix_scale_t proc = (matrix_scale_t)get_export(get_d3dx10_43(), "D3DXMatrixScaling");
    return proc ? proc(out, x, y, z) : out;
}

void *WINAPI D3DXMatrixTranslation(void *out, float x, float y, float z)
{
    matrix_scale_t proc = (matrix_scale_t)get_export(get_d3dx10_43(), "D3DXMatrixTranslation");
    return proc ? proc(out, x, y, z) : out;
}

void *WINAPI D3DXMatrixMultiply(void *out, const void *a, const void *b)
{
    matrix_two_t proc = (matrix_two_t)get_export(get_d3dx10_43(), "D3DXMatrixMultiply");
    return proc ? proc(out, a, b) : out;
}

void *WINAPI D3DXVec3TransformCoord(void *out, const void *v, const void *m)
{
    vec3_transform_coord_t proc = (vec3_transform_coord_t)get_export(
        get_d3dx10_43(), "D3DXVec3TransformCoord");
    return proc ? proc(out, v, m) : out;
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, void *reserved)
{
    switch (reason)
    {
        case DLL_PROCESS_ATTACH:
        {
            char path[MAX_PATH];
            char *last;

            DisableThreadLibraryCalls(instance);
            if (GetModuleFileNameA(instance, path, sizeof(path)))
            {
                last = strrchr(path, '\\');
                if (last)
                    *last = 0;
                snprintf(d3dx10_module_dir, sizeof(d3dx10_module_dir), "%s", path);
                NV_D3DX10_LOG(stderr, "nv-d3dx10: module dir %s\n", d3dx10_module_dir);
            }
            get_d3dx10_43();
            break;
        }
        case DLL_PROCESS_DETACH:
            break;
    }
    return TRUE;
}
