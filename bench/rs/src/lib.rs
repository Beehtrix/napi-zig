//! Benchmark workloads, napi-rs version.
use napi::bindgen_prelude::Buffer;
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
