package com.edde746.plezy.floating

import android.content.Context
import android.graphics.Color
import android.view.View
import android.widget.FrameLayout
import kotlin.math.min

/**
 * Fork: a view that keeps its full size in the floating window and is only
 * scaled down, so that the picture in its middle fills the window. YouTube
 * picks the quality by the player's size: made smaller for real, it would
 * switch down and pause to load, and switch up again afterwards.
 */
class KeptSizeFrame(context: Context) : FrameLayout(context) {
  private var fullWidth = 0
  private var fullHeight = 0

  /** Shape of the picture, width by height. */
  var pictureRatio = 16f / 9f
    set(value) {
      if (value <= 0 || field == value) return
      field = value
      requestLayout()
    }

  init {
    setBackgroundColor(Color.BLACK)
  }

  override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
    val width = MeasureSpec.getSize(widthMeasureSpec)
    val height = MeasureSpec.getSize(heightMeasureSpec)
    setMeasuredDimension(width, height)
    // Full screen, or turned; the small window is always well below that.
    if (width.toLong() * height >= fullWidth.toLong() * fullHeight * 9 / 10) {
      fullWidth = width
      fullHeight = height
    }
    val exactWidth = MeasureSpec.makeMeasureSpec(fullWidth, MeasureSpec.EXACTLY)
    val exactHeight = MeasureSpec.makeMeasureSpec(fullHeight, MeasureSpec.EXACTLY)
    for (i in 0 until childCount) getChildAt(i).measure(exactWidth, exactHeight)
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
    val width = right - left
    val height = bottom - top
    val small = width != fullWidth || height != fullHeight
    // The picture inside the full-size player.
    val pictureWidth = min(fullWidth.toFloat(), fullHeight * pictureRatio)
    val scale = if (small && pictureWidth > 0) min(width / pictureWidth, height * pictureRatio / pictureWidth) else 1f
    for (i in 0 until childCount) {
      val child = getChildAt(i)
      child.layout(0, 0, fullWidth, fullHeight)
      child.pivotX = 0f
      child.pivotY = 0f
      child.scaleX = scale
      child.scaleY = scale
      child.translationX = (width - fullWidth * scale) / 2
      child.translationY = (height - fullHeight * scale) / 2
    }
  }

  override fun onViewRemoved(child: View) {
    super.onViewRemoved(child)
    child.scaleX = 1f
    child.scaleY = 1f
    child.translationX = 0f
    child.translationY = 0f
  }
}
