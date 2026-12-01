//! Benchmark workloads, napi-rs version. The same functions exist in
//! `../../zig/lib.zig` (napi-zig), `../../c/addon.c` (hand-written
//! Node-API) and `../../run.mjs` (plain JavaScript).
use std::future::Future;

use napi::bindgen_prelude::*;
use napi::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use napi_derive::napi;

#[napi]
pub fn add(a: i32, b: i32) -> i32 {
    a.wrapping_add(b)
}

#[napi]
pub fn greet(name: String) -> String {
    format!("Hello, {name}!")
}

#[napi]
pub fn sum_array(values: Vec<f64>) -> f64 {
    values.iter().sum()
}

#[napi]
pub fn sum_buffer(buffer: Buffer) -> u32 {
    buffer.iter().fold(0u32, |total, byte| total.wrapping_add(*byte as u32))
}

#[napi(object)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[napi]
pub fn midpoint(a: Point, b: Point) -> Point {
    Point { x: (a.x + b.x) / 2.0, y: (a.y + b.y) / 2.0 }
}

#[napi]
pub fn fib(n: u32) -> u32 {
    if n < 2 { n } else { fib(n - 1) + fib(n - 2) }
}

#[napi]
pub struct Counter {
    value: i32,
}

#[napi]
impl Counter {
    #[napi(constructor)]
    pub fn new(start: i32) -> Self {
        Counter { value: start }
    }

    #[napi]
    pub fn inc(&mut self) -> i32 {
        self.value = self.value.wrapping_add(1);
        self.value
    }
}

// --- strings ---------------------------------------------------------------------

#[napi]
pub fn utf8_length(text: String) -> u32 {
    text.len() as u32
}

/// Upper-cases the owned `String` napi-rs converted in place, like napi-zig
/// does with its arena copy.
#[napi]
pub fn upper_ascii(mut text: String) -> String {
    text.make_ascii_uppercase();
    text
}

// --- typed arrays ----------------------------------------------------------------

/// A plain, ordered sum (no reassociation, so no SIMD on any side).
#[napi]
pub fn sum_float64(values: Float64Array) -> f64 {
    let mut total = 0.0;
    for v in values.iter() {
        total += *v;
    }
    total
}

// --- class churn -----------------------------------------------------------------

#[napi]
pub struct Particle {
    pub x: f64,
    pub y: f64,
    pub z: f64,
}

#[napi]
impl Particle {
    #[napi(constructor)]
    pub fn new(x: f64, y: f64, z: f64) -> Self {
        Particle { x, y, z }
    }
}

// --- nested objects --------------------------------------------------------------

#[napi(object)]
pub struct Customer {
    pub name: String,
    pub email: String,
}

#[napi(object)]
pub struct LineItem {
    pub sku: String,
    pub qty: u32,
    pub price: f64,
}

#[napi(object)]
pub struct Order {
    pub id: u32,
    pub customer: Customer,
    pub items: Vec<LineItem>,
    pub tags: Vec<String>,
}

#[napi(object)]
pub struct Summary {
    pub orders: u32,
    pub items: u32,
    pub total: f64,
}

#[napi]
pub fn summarize_orders(orders: Vec<Order>) -> Summary {
    let mut summary = Summary { orders: orders.len() as u32, items: 0, total: 0.0 };
    for order in &orders {
        for item in &order.items {
            summary.items += item.qty;
            summary.total += item.qty as f64 * item.price;
        }
    }
    summary
}

#[napi]
pub fn make_orders(count: u32) -> Vec<Order> {
    (0..count)
        .map(|i| Order {
            id: i,
            customer: Customer { name: format!("customer {i}"), email: format!("c{i}@example.com") },
            items: (0..3u32)
                .map(|j| LineItem { sku: format!("sku-{i}-{j}"), qty: j + 1, price: i as f64 + 0.5 })
                .collect(),
            tags: vec!["new".to_string(), "priority".to_string()],
        })
        .collect()
}

// --- async tasks -----------------------------------------------------------------

pub struct AddTask {
    a: i32,
    b: i32,
}

impl Task for AddTask {
    type Output = i32;
    type JsValue = i32;

    fn compute(&mut self) -> Result<i32> {
        Ok(self.a.wrapping_add(self.b))
    }

    fn resolve(&mut self, _env: Env, output: i32) -> Result<i32> {
        Ok(output)
    }
}

/// `add` as an `AsyncTask` (libuv thread pool, like napi-zig's `Async`).
#[napi]
pub fn add_async(a: i32, b: i32) -> AsyncTask<AddTask> {
    AsyncTask::new(AddTask { a, b })
}

/// `add` as an `async fn` (tokio runtime).
#[napi]
pub async fn add_async_fn(a: i32, b: i32) -> i32 {
    a.wrapping_add(b)
}

pub struct FibTask {
    n: u32,
}

impl Task for FibTask {
    type Output = u32;
    type JsValue = u32;

    fn compute(&mut self) -> Result<u32> {
        Ok(fib(self.n))
    }

    fn resolve(&mut self, _env: Env, output: u32) -> Result<u32> {
        Ok(output)
    }
}

#[napi]
pub fn fib_async(n: u32) -> AsyncTask<FibTask> {
    AsyncTask::new(FibTask { n })
}

// --- thread-safe functions -------------------------------------------------------

/// Calls `callback(0)` ... `callback(count - 1)` from a new native thread.
#[napi]
pub fn call_from_thread(count: u32, callback: ThreadsafeFunction<u32, (), u32, Status, false>) {
    std::thread::spawn(move || {
        for i in 0..count {
            if callback.call(i, ThreadsafeFunctionCallMode::Blocking) != Status::Ok {
                return;
            }
        }
    });
}

// --- async iterators -------------------------------------------------------------

#[napi(async_iterator)]
pub struct Range {
    next_value: u32,
    limit: u32,
}

#[napi]
impl AsyncGenerator for Range {
    type Yield = u32;
    type Next = ();
    type Return = ();

    fn next(&mut self, _value: Option<()>) -> impl Future<Output = Result<Option<u32>>> + Send + 'static {
        let item = if self.next_value == self.limit {
            None
        } else {
            self.next_value += 1;
            Some(self.next_value - 1)
        };
        async move { Ok(item) }
    }
}

#[napi]
pub fn range(limit: u32) -> Range {
    Range { next_value: 0, limit }
}
