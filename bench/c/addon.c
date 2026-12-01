// Benchmark workloads written directly against the Node-API C interface:
// the baseline that any binding layer is measured against.
#include <node_api.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#endif

#define CHECK(call)                                                    \
  do {                                                                 \
    if ((call) != napi_ok) {                                           \
      napi_throw_error(env, NULL, "Node-API call failed");             \
      return NULL;                                                     \
    }                                                                  \
  } while (0)

static napi_value Add(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  int32_t a, b;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_value_int32(env, argv[0], &a));
  CHECK(napi_get_value_int32(env, argv[1], &b));
  CHECK(napi_create_int32(env, (int32_t)((uint32_t)a + (uint32_t)b), &result));
  return result;
}

static napi_value Greet(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  size_t len;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_value_string_utf8(env, argv[0], NULL, 0, &len));
  char* name = malloc(len + 1);
  char* out = malloc(len + 16);
  if (napi_get_value_string_utf8(env, argv[0], name, len + 1, NULL) != napi_ok) {
    free(name);
    free(out);
    napi_throw_error(env, NULL, "Node-API call failed");
    return NULL;
  }
  int written = snprintf(out, len + 16, "Hello, %s!", name);
  napi_status status = napi_create_string_utf8(env, out, (size_t)written, &result);
  free(name);
  free(out);
  CHECK(status);
  return result;
}

static napi_value SumArray(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  uint32_t len;
  double total = 0;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_array_length(env, argv[0], &len));
  for (uint32_t i = 0; i < len; i++) {
    napi_value element;
    double value;
    CHECK(napi_get_element(env, argv[0], i, &element));
    CHECK(napi_get_value_double(env, element, &value));
    total += value;
  }
  CHECK(napi_create_double(env, total, &result));
  return result;
}

static napi_value MakeArray(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  uint32_t count;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_value_uint32(env, argv[0], &count));
  CHECK(napi_create_array_with_length(env, count, &result));
  for (uint32_t i = 0; i < count; i++) {
    napi_value element;
    CHECK(napi_create_double(env, i * 0.5, &element));
    CHECK(napi_set_element(env, result, i, element));
  }
  return result;
}

static napi_value SumBuffer(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  void* data;
  size_t len;
  uint32_t total = 0;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_buffer_info(env, argv[0], &data, &len));
  for (size_t i = 0; i < len; i++) total += ((uint8_t*)data)[i];
  CHECK(napi_create_uint32(env, total, &result));
  return result;
}

static napi_status GetPoint(napi_env env, napi_value object, double* x, double* y) {
  napi_value value;
  napi_status status;
  if ((status = napi_get_named_property(env, object, "x", &value)) != napi_ok) return status;
  if ((status = napi_get_value_double(env, value, x)) != napi_ok) return status;
  if ((status = napi_get_named_property(env, object, "y", &value)) != napi_ok) return status;
  return napi_get_value_double(env, value, y);
}

static napi_value Midpoint(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  double ax, ay, bx, by;
  napi_value result, x, y;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(GetPoint(env, argv[0], &ax, &ay));
  CHECK(GetPoint(env, argv[1], &bx, &by));
  CHECK(napi_create_object(env, &result));
  CHECK(napi_create_double(env, (ax + bx) / 2, &x));
  CHECK(napi_create_double(env, (ay + by) / 2, &y));
  CHECK(napi_set_named_property(env, result, "x", x));
  CHECK(napi_set_named_property(env, result, "y", y));
  return result;
}

static uint32_t fib(uint32_t n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

static napi_value Fib(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  uint32_t n;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_value_uint32(env, argv[0], &n));
  CHECK(napi_create_uint32(env, fib(n), &result));
  return result;
}

static void CounterFinalize(napi_env env, void* data, void* hint) {
  (void)env;
  (void)hint;
  free(data);
}

static napi_value CounterNew(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_value this_arg;
  int32_t* value = malloc(sizeof(int32_t));
  CHECK(napi_get_cb_info(env, info, &argc, argv, &this_arg, NULL));
  CHECK(napi_get_value_int32(env, argv[0], value));
  CHECK(napi_wrap(env, this_arg, value, CounterFinalize, NULL, NULL));
  return this_arg;
}

static napi_value CounterInc(napi_env env, napi_callback_info info) {
  napi_value this_arg;
  void* data;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, NULL, NULL, &this_arg, NULL));
  CHECK(napi_unwrap(env, this_arg, &data));
  int32_t* value = data;
  *value = (int32_t)((uint32_t)*value + 1);
  CHECK(napi_create_int32(env, *value, &result));
  return result;
}

// --- strings ---------------------------------------------------------------

// Reads a string argument into a malloc'ed UTF-8 buffer (two calls: length,
// then copy).
static char* GetString(napi_env env, napi_value value, size_t* len) {
  if (napi_get_value_string_utf8(env, value, NULL, 0, len) != napi_ok) return NULL;
  char* buf = malloc(*len + 1);
  if (buf == NULL) return NULL;
  if (napi_get_value_string_utf8(env, value, buf, *len + 1, NULL) != napi_ok) {
    free(buf);
    return NULL;
  }
  return buf;
}

static napi_value Utf8Length(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  size_t len;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  char* text = GetString(env, argv[0], &len);
  if (text == NULL) {
    napi_throw_type_error(env, NULL, "expected string");
    return NULL;
  }
  free(text);
  CHECK(napi_create_uint32(env, (uint32_t)len, &result));
  return result;
}

static napi_value UpperAscii(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  size_t len;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  char* text = GetString(env, argv[0], &len);
  if (text == NULL) {
    napi_throw_type_error(env, NULL, "expected string");
    return NULL;
  }
  for (size_t i = 0; i < len; i++) {
    if (text[i] >= 'a' && text[i] <= 'z') text[i] -= 'a' - 'A';
  }
  napi_status status = napi_create_string_utf8(env, text, len, &result);
  free(text);
  CHECK(status);
  return result;
}

// --- typed arrays ----------------------------------------------------------

static napi_value SumFloat64(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_typedarray_type type;
  size_t len;
  void* data;
  double total = 0;
  napi_value result;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_typedarray_info(env, argv[0], &type, &len, &data, NULL, NULL));
  if (type != napi_float64_array) {
    napi_throw_type_error(env, NULL, "expected a Float64Array");
    return NULL;
  }
  for (size_t i = 0; i < len; i++) total += ((double*)data)[i];
  CHECK(napi_create_double(env, total, &result));
  return result;
}

// --- class churn -----------------------------------------------------------

static napi_value ParticleNew(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value argv[3];
  napi_value this_arg;
  double* xyz = malloc(3 * sizeof(double));
  CHECK(napi_get_cb_info(env, info, &argc, argv, &this_arg, NULL));
  for (int i = 0; i < 3; i++) CHECK(napi_get_value_double(env, argv[i], &xyz[i]));
  CHECK(napi_wrap(env, this_arg, xyz, CounterFinalize, NULL, NULL));
  return this_arg;
}

// --- async tasks -----------------------------------------------------------

typedef struct {
  napi_async_work work;
  napi_deferred deferred;
  int32_t a, b;
  uint32_t result;
  int fib;
} Task;

static void TaskExecute(napi_env env, void* data) {
  (void)env;
  Task* task = data;
  task->result = task->fib ? fib((uint32_t)task->a) : (uint32_t)task->a + (uint32_t)task->b;
}

static void TaskComplete(napi_env env, napi_status status, void* data) {
  Task* task = data;
  napi_value value;
  if (status == napi_ok) {
    if (task->fib) {
      napi_create_uint32(env, task->result, &value);
    } else {
      napi_create_int32(env, (int32_t)task->result, &value);
    }
    napi_resolve_deferred(env, task->deferred, value);
  } else {
    napi_get_undefined(env, &value);
    napi_reject_deferred(env, task->deferred, value);
  }
  napi_delete_async_work(env, task->work);
  free(task);
}

static napi_value StartTask(napi_env env, napi_callback_info info, int is_fib) {
  size_t argc = 2;
  napi_value argv[2];
  napi_value name, promise;
  Task* task = calloc(1, sizeof(Task));
  task->fib = is_fib;
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_value_int32(env, argv[0], &task->a));
  if (!is_fib) CHECK(napi_get_value_int32(env, argv[1], &task->b));
  CHECK(napi_create_string_utf8(env, "bench", NAPI_AUTO_LENGTH, &name));
  CHECK(napi_create_promise(env, &task->deferred, &promise));
  CHECK(napi_create_async_work(env, NULL, name, TaskExecute, TaskComplete, task, &task->work));
  CHECK(napi_queue_async_work(env, task->work));
  return promise;
}

static napi_value AddAsync(napi_env env, napi_callback_info info) { return StartTask(env, info, 0); }
static napi_value FibAsync(napi_env env, napi_callback_info info) { return StartTask(env, info, 1); }

// --- thread-safe functions -------------------------------------------------

typedef struct {
  napi_threadsafe_function tsfn;
  uint32_t count;
} CallLoop;

static void CallJs(napi_env env, napi_value js_cb, void* context, void* data) {
  (void)context;
  if (env == NULL) return;
  napi_value undefined, arg;
  napi_get_undefined(env, &undefined);
  napi_create_uint32(env, (uint32_t)(uintptr_t)data, &arg);
  napi_call_function(env, undefined, js_cb, 1, &arg, NULL);
}

#ifdef _WIN32
static DWORD WINAPI CallLoopThread(void* data) {
#else
static void* CallLoopThread(void* data) {
#endif
  CallLoop* loop = data;
  for (uint32_t i = 0; i < loop->count; i++) {
    if (napi_call_threadsafe_function(loop->tsfn, (void*)(uintptr_t)i, napi_tsfn_blocking) != napi_ok) break;
  }
  napi_release_threadsafe_function(loop->tsfn, napi_tsfn_release);
  free(loop);
  return 0;
}

static napi_value CallFromThread(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_value name;
  CallLoop* loop = malloc(sizeof(CallLoop));
  CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
  CHECK(napi_get_value_uint32(env, argv[0], &loop->count));
  CHECK(napi_create_string_utf8(env, "bench", NAPI_AUTO_LENGTH, &name));
  CHECK(napi_create_threadsafe_function(env, argv[1], NULL, name, 0, 1, NULL, NULL, NULL, CallJs, &loop->tsfn));
#ifdef _WIN32
  HANDLE thread = CreateThread(NULL, 0, CallLoopThread, loop, 0, NULL);
  if (thread != NULL) CloseHandle(thread);
#else
  pthread_t thread;
  if (pthread_create(&thread, NULL, CallLoopThread, loop) == 0) pthread_detach(thread);
#endif
  return NULL;
}

NAPI_MODULE_INIT(/* env, exports */) {
  napi_property_descriptor functions[] = {
      {"add", NULL, Add, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"greet", NULL, Greet, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"sumArray", NULL, SumArray, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"makeArray", NULL, MakeArray, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"sumBuffer", NULL, SumBuffer, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"midpoint", NULL, Midpoint, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"fib", NULL, Fib, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"utf8Length", NULL, Utf8Length, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"upperAscii", NULL, UpperAscii, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"sumFloat64", NULL, SumFloat64, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"addAsync", NULL, AddAsync, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"fibAsync", NULL, FibAsync, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"callFromThread", NULL, CallFromThread, NULL, NULL, NULL, napi_default_jsproperty, NULL},
  };
  napi_property_descriptor methods[] = {
      {"inc", NULL, CounterInc, NULL, NULL, NULL, napi_default_method, NULL},
  };
  napi_value counter, particle;
  CHECK(napi_define_properties(env, exports, sizeof(functions) / sizeof(functions[0]), functions));
  CHECK(napi_define_class(env, "Counter", NAPI_AUTO_LENGTH, CounterNew, NULL, 1, methods, &counter));
  CHECK(napi_set_named_property(env, exports, "Counter", counter));
  CHECK(napi_define_class(env, "Particle", NAPI_AUTO_LENGTH, ParticleNew, NULL, 0, NULL, &particle));
  CHECK(napi_set_named_property(env, exports, "Particle", particle));
  return exports;
}
