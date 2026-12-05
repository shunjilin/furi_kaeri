import friendly_id
import gleam/list
import gleam/string
import glearray

const icons = [
  "🐸",
  "🦄",
  "🦁",
  "🦊",
  "🐶",
  "🐱",
  "🐵",
  "🐰",
  "🐻",
  "🐲",
  "🦀",
  "🐞",
  "🦞",
  "🐙",
  "🦑",
  "🐔",
  "🐼",
  "🐨",
  "🐤",
  "🐧",
]

const predicates = [
  "foolish",
  "bombastic",
  "sassy",
  "gullible",
  "nimble",
  "obtuse",
  "evasive",
  "queasy",
  "quaint",
  "whimsical",
  "prancy",
  "social",
]

const objects = [
  "carp",
  "rug",
  "willow",
  "cupid",
  "trousers",
  "spatula",
  "tricycle",
  "pumpkin",
  "peanut",
  "quiche",
  "yuzu",
  "cheesecake",
  "ninja",
]

fn random_icon() -> String {
  case list.sample(icons, 1) {
    [icon] -> icon
    _ -> ""
  }
}

pub fn generate_nickname() -> String {
  random_icon()
  <> " "
  <> friendly_id.new_generator_with_words(
    objects: glearray.from_list(objects),
    predicates: glearray.from_list(predicates),
  )
  |> friendly_id.set_generator_separator(" ")
  |> friendly_id.set_generator_transform_fn(string.capitalise)
  |> friendly_id.generate()
}
