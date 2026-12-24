// Minimal fxc.exe replacement for machines without the Windows SDK.
// GPUI's build script only needs: /nologo /T profile /E entry /Fo out [/Od|/Zi|/O3...] file.
// It calls the same compiler fxc uses, D3DCompiler_47.dll, which ships with Windows.
#define COBJMACROS
#include <windows.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *profile = NULL, *entry = NULL, *out = NULL, *in = NULL;
    UINT flags = 0;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!strcmp(a, "/nologo")) continue;
        else if (!strcmp(a, "/T") && i + 1 < argc) profile = argv[++i];
        else if (!strcmp(a, "/E") && i + 1 < argc) entry = argv[++i];
        else if (!strcmp(a, "/Fo") && i + 1 < argc) out = argv[++i];
        else if (!strcmp(a, "/Od")) flags |= D3DCOMPILE_SKIP_OPTIMIZATION;
        else if (!strcmp(a, "/Zi")) flags |= D3DCOMPILE_DEBUG;
        else if (!strcmp(a, "/O3")) flags |= D3DCOMPILE_OPTIMIZATION_LEVEL3;
        else if (a[0] == '/') { fprintf(stderr, "fxc-shim: unsupported option %s\n", a); return 2; }
        else in = a;
    }
    if (!profile || !entry || !out || !in) { fprintf(stderr, "fxc-shim: missing arguments\n"); return 2; }

    WCHAR win[32768], wout[32768];
    if (!MultiByteToWideChar(CP_ACP, 0, in, -1, win, 32768) ||
        !MultiByteToWideChar(CP_ACP, 0, out, -1, wout, 32768)) return 2;

    ID3DBlob *code = NULL, *errors = NULL;
    HRESULT hr = D3DCompileFromFile(win, NULL, D3D_COMPILE_STANDARD_FILE_INCLUDE, entry, profile, flags, 0, &code, &errors);
    if (errors) {
        fwrite(ID3D10Blob_GetBufferPointer(errors), 1, ID3D10Blob_GetBufferSize(errors), stderr);
        ID3D10Blob_Release(errors);
    }
    if (FAILED(hr)) { fprintf(stderr, "fxc-shim: compile failed 0x%08lx\n", (unsigned long)hr); return 1; }
    hr = D3DWriteBlobToFile(code, wout, TRUE);
    ID3D10Blob_Release(code);
    if (FAILED(hr)) { fprintf(stderr, "fxc-shim: write failed 0x%08lx\n", (unsigned long)hr); return 1; }
    return 0;
}
