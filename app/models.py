from sqlalchemy import Column, Integer, Float, String, DateTime
from datetime import datetime
from database import Base


class SensorReading(Base):
    __tablename__ = "sensor_readings"

    id          = Column(Integer, primary_key=True, index=True)
    timestamp   = Column(DateTime, default=datetime.utcnow, nullable=False)
    temperature = Column(Float, nullable=False)
    humidity    = Column(Float, nullable=False)
    device_id   = Column(String(50), default="ESP32-CAM-01", nullable=False)
