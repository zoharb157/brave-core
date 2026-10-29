// Copyright 2021 The Brave Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Styles a SwiftUI `TextField` to use some of the aspects from Brave's design system.
///
/// We cannot style the placeholder unfortunately.
///
/// - Warning: This uses a private SwiftUI API which may break in the future (or if Apple ever provides a
///            non-private version of this API). Should be checked at each major OS release. If it breaks,
///            change to a regular `ViewModifier`
public struct BraveTextFieldStyle: TextFieldStyle {
  var strokeColor: Color?
  var lineWidthFactor: CGFloat?
  var backgroundColor: Color?
  var cornerRadius: CGFloat?

  public init(
    strokeColor: Color? = nil,
    lineWidthFactor: CGFloat? = nil,
    backgroundColor: Color? = nil,
    cornerRadius: CGFloat? = nil
  ) {
    self.strokeColor = strokeColor
    self.lineWidthFactor = lineWidthFactor
    self.backgroundColor = backgroundColor
    self.cornerRadius = cornerRadius
  }

  public func _body(configuration: TextField<_Label>) -> some View {
    configuration
      .modifier(
        BraveInputStyleModifier(
          strokeColor: strokeColor,
          lineWidthFactor: lineWidthFactor,
          backgroundColor: backgroundColor,
          cornerRadius: cornerRadius
        )
      )
  }
}
