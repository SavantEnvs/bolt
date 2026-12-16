/* Compile AND execute a Bolt module from fuzz input: tokenizer, parser/type checker, compiler,
 * VM, GC and the stdlib natives (bt_run in bolt.c). */
#include "fuzz_common.h"

int LLVMFuzzerInitialize(int* argc, char*** argv)
{
	(void)argc; (void)argv;
	fuzz_quiet_stdin();
	return 0;
}

int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size)
{
	/* math.random_seed calls libc srand() and math.random reads rand() (boltstd_math.c): reset the
	 * process-global libc RNG so an earlier input's seed or call count can't change this one. */
	srand(0);
	char* src = fuzz_cstr(data, size);
	if (!src) return 0;
	bt_Context* ctx = fuzz_open();
	bt_run(ctx, src);
	bt_close(ctx);
	free(src);
	return 0;
}
