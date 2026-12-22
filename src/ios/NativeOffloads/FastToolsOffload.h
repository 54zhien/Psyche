//
//  FastToolsOffload.h
//  PsycheApp
//
//  Native high-speed CLI offloads for CPU/I/O-heavy agent & shell workloads:
//    - psyche-search   Multi-threaded file & text search (rg-compatible)
//    - psyche-fetch    Native Apple NSURLSession HTTP/2+3 client
//    - psyche-json     Native JSON query, filter, format & surgical edit
//    - psyche-archive  Native libcompression zip/unzip/gzip/gunzip/tar
//

#ifndef FastToolsOffload_h
#define FastToolsOffload_h

/// Register all native fast CLI offload handlers and ensure /usr/local/bin stubs.
void fast_tools_offload_register(void);

#endif /* FastToolsOffload_h */
