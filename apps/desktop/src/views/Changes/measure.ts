import { createContext, useContext, useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'

/** A value made from an element's width (`onGeometryChange`); a new width renders only when it changes the value. */
export function useWidthValue<T>(ref: RefObject<HTMLElement | null>, initial: T, select: (width: number) => T): T {
  const [value, setValue] = useState(initial)
  const latest = useRef(select)
  useLayoutEffect(() => {
    latest.current = select
  })
  useLayoutEffect(() => {
    const element = ref.current
    if (!element) return
    const measure = () => setValue(latest.current(element.getBoundingClientRect().width))
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(element)
    return () => observer.disconnect()
  }, [ref])
  return value
}

type WatchNear = (element: Element, report: (near: boolean) => void) => () => void

/** Tells the parts of a long scrolling list when they come near the screen; one observer for all of them. */
export const NearContext = createContext<WatchNear | null>(null)

/** The value for `NearContext`, for the scrolling element of `scroller`. */
export function useNearObserver(scroller: RefObject<HTMLElement | null>): WatchNear {
  const [watch] = useState((): WatchNear => {
    const reports = new Map<Element, (near: boolean) => void>()
    let observer: IntersectionObserver | null = null
    return (element, report) => {
      observer ??= new IntersectionObserver(
        (entries) => {
          for (const entry of entries) reports.get(entry.target)?.(entry.isIntersecting)
        },
        { root: scroller.current, rootMargin: '600px 0px' },
      )
      reports.set(element, report)
      observer.observe(element)
      return () => {
        reports.delete(element)
        observer?.unobserve(element)
        if (reports.size > 0) return
        observer?.disconnect()
        observer = null
      }
    }
  })
  return watch
}

/** Whether the element is on the screen or close to it. */
export function useIsNear(ref: RefObject<Element | null>, initial: boolean): boolean {
  const watch = useContext(NearContext)
  const [near, setNear] = useState(initial)
  useEffect(() => {
    const element = ref.current
    if (element && watch) return watch(element, setNear)
  }, [ref, watch])
  return near
}
