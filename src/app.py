from __future__ import annotations

import pandas as pd
import streamlit as st
import yfinance as yf
from ta import trend, volume

HIDE_STREAMLIT_STYLE = """
            <style>
            .report-container {
                margin-top: -2em;
            }
            #MainMenu {
                visibility: hidden;
            }
            .stDeployButton {display:none;}
            footer {
                visibility: hidden;
            }
            footer:after {
                content:'Data Source: Yahoo Finance';
                visibility: visible;
                display: block;
                position: relative;
                padding: 5px;
                top: 2px;
            }
            </style>
            """


def get_data(ticker: str, start: str) -> pd.DataFrame | None:
    try:
        history = yf.Ticker(ticker).history(period="max", start=start)
    except Exception:  # noqa: BLE001 - yfinance raises different errors per provider
        st.error("Unable to load price data. Check the ticker and try again.")
        return None
    if history.empty:
        st.warning("No price data returned for that ticker and start date.")
        return None
    return history


def start_date_input() -> str:
    start_year = st.text_input(label="Start Year", value="2018")
    return f"{start_year}-01-01"


def render_volume_chart(history: pd.DataFrame, ticker: str) -> None:
    indicator = st.selectbox(
        label="Indicator", options=["Volume", "Force Index"], key=0
    )

    if indicator == "Volume":
        history = history[["Close", "Volume"]]
        st.line_chart(data=history["Close"], width=500, height=400)
        st.bar_chart(data=history["Volume"], width=500, height=150)
    else:
        expander = st.expander(label="Force Index Parameters")
        window = expander.slider(
            label="Window", value=13, min_value=1, max_value=20
        )
        history[f"fi_{window}"] = volume.force_index(
            close=history["Close"], volume=history["Volume"], window=window
        )
        history = history[["Close", "Volume", f"fi_{window}"]]
        st.line_chart(data=history["Close"], width=500, height=400)
        st.area_chart(data=history[f"fi_{window}"], width=500, height=200)

    st.download_button(
        label="Download Data",
        data=history.to_csv(),
        file_name=f"{ticker}.csv",
    )


def render_trend_chart(history: pd.DataFrame, ticker: str) -> None:
    indicator = st.selectbox(
        label="Indicator",
        options=["Simple Moving Average", "Exponential Moving Average"],
        key=1,
    )

    if indicator == "Simple Moving Average":
        expander = st.expander(label="SMA Parameters")
        short_window = expander.slider(
            label="Window 1", value=30, min_value=1, max_value=200
        )
        long_window = expander.slider(
            label="Window 2", value=100, min_value=1, max_value=200
        )
        history[f"sma{short_window}"] = trend.sma_indicator(
            close=history["Close"], window=short_window
        )
        history[f"sma{long_window}"] = trend.sma_indicator(
            close=history["Close"], window=long_window
        )
        columns = ["Close", f"sma{short_window}", f"sma{long_window}"]
        st.line_chart(data=history[columns], width=500, height=550)
    else:
        expander = st.expander(label="EMA Parameters")
        short_window = expander.slider(
            label="Window 1", value=30, min_value=1, max_value=200
        )
        long_window = expander.slider(
            label="Window 2", value=100, min_value=1, max_value=200
        )
        history[f"ema{short_window}"] = trend.ema_indicator(
            close=history["Close"], window=short_window
        )
        history[f"ema{long_window}"] = trend.ema_indicator(
            close=history["Close"], window=long_window
        )
        columns = ["Close", f"ema{short_window}", f"ema{long_window}"]
        st.line_chart(data=history[columns], width=500, height=550)

    st.download_button(
        label="Download Data",
        data=history.to_csv(),
        file_name=f"{ticker}.csv",
    )


def main() -> None:
    st.set_page_config(
        page_title="Technical Analysis",
        page_icon="📈",
        layout="wide",
    )
    st.markdown(HIDE_STREAMLIT_STYLE, unsafe_allow_html=True)
    ticker = st.sidebar.text_input(label="Ticker", value="AAPL")
    indicator_type = st.sidebar.selectbox(
        label="Indicator Type", options=["Volume", "Trend"]
    )
    st.sidebar.success("All charts are interactive!")

    start = start_date_input()
    history = get_data(ticker, start)
    if history is None:
        return

    if indicator_type == "Volume":
        render_volume_chart(history, ticker)
    else:
        render_trend_chart(history, ticker)


if __name__ == "__main__":
    main()
