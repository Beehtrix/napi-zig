// Benchmark workloads written directly against the Node-API C interface:
// the baseline that any binding layer is measured against.
#include <node_api.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

NAPI_MODULE_INIT(/* env, exports */) {
  napi_property_descriptor functions[] = {
      {"add", NULL, Add, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"greet", NULL, Greet, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"sumArray", NULL, SumArray, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"sumBuffer", NULL, SumBuffer, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"midpoint", NULL, Midpoint, NULL, NULL, NULL, napi_default_jsproperty, NULL},
      {"fib", NULL, Fib, NULL, NULL, NULL, napi_default_jsproperty, NULL},
  };
  napi_property_descriptor methods[] = {
      {"inc", NULL, CounterInc, NULL, NULL, NULL, napi_default_method, NULL},
  };
  napi_value counter;
  CHECK(napi_define_properties(env, exports, sizeof(functions) / sizeof(functions[0]), functions));
  CHECK(napi_define_class(env, "Counter", NAPI_AUTO_LENGTH, CounterNew, NULL, 1, methods, &counter));
  CHECK(napi_set_named_property(env, exports, "Counter", counter));
  return exports;
}
