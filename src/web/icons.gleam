//// Icons from https://lucide.dev

import lustre/attribute.{type Attribute}
import lustre/element.{type Element}
import lustre/element/svg

pub fn icon_x(attrs: List(Attribute(msg))) -> Element(msg) {
  svg.svg(
    [
      attribute.attribute("viewBox", "0 0 24 24"),
      attribute.attribute("fill", "none"),
      attribute.attribute("stroke", "currentColor"),
      attribute.attribute("stroke-width", "2"),
      attribute.attribute("stroke-linecap", "round"),
      attribute.attribute("stroke-linejoin", "round"),
      ..attrs
    ],
    [
      svg.path([attribute.attribute("d", "M18 6 6 18")]),
      svg.path([attribute.attribute("d", "m6 6 12 12")]),
    ],
  )
}
