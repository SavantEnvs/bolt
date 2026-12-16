/* Compile a Bolt module from fuzz input without executing it: tokenizer, parser/type checker
 * and bytecode compiler (bt_compile_module in bolt.c). Scripts never run, so loops can't hang. */
#include "fuzz_common.h"

int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
	char* src = fuzz_cstr(data, size);
	if (!src) return 0;
	bt_Context* ctx = fuzz_open();
	bt_compile_module(ctx, src, "fuzz");
	bt_close(ctx);
	free(src);
	return 0;
}
